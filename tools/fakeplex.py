#!/usr/bin/env python3
"""Fake plex.tv + Plex Media Server for PerfPlay tests (Python 3 stdlib + the ffmpeg CLI).

Usage: python3 tools/fakeplex.py [--port 32400]
Test media is generated once into tools/.fakeplex-cache/. Every request is recorded in memory:
GET /_log returns [{method, path, query}], POST /_log/clear empties it.
Plex Home profiles: Principal (admin), Ado (PIN 1234), Enfants (restricted: its tokens only see section 1).
"""
import argparse
import colorsys
import json
import os
import re
import secrets
import struct
import subprocess
import threading
import time
import unicodedata
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit

CACHE = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".fakeplex-cache")
MACHINE_ID = "fakeplex0000machineidentifier"
USER_TOKEN, SERVER_TOKEN = "fake-user-token", "fake-server-token"
PROFILES = [dict(id=1, uuid="fakeprincipal", title="Principal", admin=True, protected=False, restricted=False),
            dict(id=2, uuid="fakeado", title="Ado", admin=False, protected=True, restricted=False),
            dict(id=3, uuid="fakeenfants", title="Enfants", admin=False, protected=False, restricted=True)]
PROFILE_TOKENS = {"fake-token-" + u["uuid"] for u in PROFILES}  # accepted everywhere, as the spec asks
# Server accessToken that /api/v2/resources gives each profile; Principal is the owner, so it keeps SERVER_TOKEN.
SERVER_TOKENS = {u["uuid"]: SERVER_TOKEN if u["admin"] else "fake-server-token-" + u["uuid"] for u in PROFILES}
PMS_TOKENS = set(SERVER_TOKENS.values()) | PROFILE_TOKENS
TOKEN_PROFILE = {USER_TOKEN: "fakeprincipal", **{"fake-token-" + u: u for u in SERVER_TOKENS},
                 **{t: u for u, t in SERVER_TOKENS.items()}}
ALLOWED = {"fakeenfants": {"1"}}  # like a real PMS, a restricted profile's tokens only reach these sections
DECIDED = set()  # transcode sessions opened by a decision (subtitle extraction needs one)
HIDDEN = set()  # ratingKeys removed from the continue hub until played again
QUEUE = {}  # download-queue item id -> {"key", "polls"}: converted copies for the Freebox (Plex.convert)
DURATION = 60000  # every item plays the same 60 s test video
LOCK = threading.RLock()
LOG, PINS, POSTERS = [], {}, {}

# --- tiny 5x7 bitmap font (columns, bit 0 = top row) for the DIRECT/TRANSCODE labels and poster initials
FONT = dict(zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ?", [
    (0x7C, 0x12, 0x11, 0x12, 0x7C), (0x7F, 0x49, 0x49, 0x49, 0x36), (0x3E, 0x41, 0x41, 0x41, 0x22),
    (0x7F, 0x41, 0x41, 0x22, 0x1C), (0x7F, 0x49, 0x49, 0x49, 0x41), (0x7F, 0x09, 0x09, 0x09, 0x01),
    (0x3E, 0x41, 0x49, 0x49, 0x7A), (0x7F, 0x08, 0x08, 0x08, 0x7F), (0x00, 0x41, 0x7F, 0x41, 0x00),
    (0x20, 0x40, 0x41, 0x3F, 0x01), (0x7F, 0x08, 0x14, 0x22, 0x41), (0x7F, 0x40, 0x40, 0x40, 0x40),
    (0x7F, 0x02, 0x0C, 0x02, 0x7F), (0x7F, 0x04, 0x08, 0x10, 0x7F), (0x3E, 0x41, 0x41, 0x41, 0x3E),
    (0x7F, 0x09, 0x09, 0x09, 0x06), (0x3E, 0x41, 0x51, 0x21, 0x5E), (0x7F, 0x09, 0x19, 0x29, 0x46),
    (0x46, 0x49, 0x49, 0x49, 0x31), (0x01, 0x01, 0x7F, 0x01, 0x01), (0x3F, 0x40, 0x40, 0x40, 0x3F),
    (0x1F, 0x20, 0x40, 0x20, 0x1F), (0x3F, 0x40, 0x38, 0x40, 0x3F), (0x63, 0x14, 0x08, 0x14, 0x63),
    (0x07, 0x08, 0x70, 0x08, 0x07), (0x61, 0x51, 0x49, 0x45, 0x43), (0x02, 0x01, 0x51, 0x09, 0x06)]))
FONT.update(zip("0123456789 ':-.,!()&", [
    (0x3E, 0x51, 0x49, 0x45, 0x3E), (0x00, 0x42, 0x7F, 0x40, 0x00), (0x42, 0x61, 0x51, 0x49, 0x46),
    (0x21, 0x41, 0x45, 0x4B, 0x31), (0x18, 0x14, 0x12, 0x7F, 0x10), (0x27, 0x45, 0x45, 0x45, 0x39),
    (0x3C, 0x4A, 0x49, 0x49, 0x30), (0x01, 0x71, 0x09, 0x05, 0x03), (0x36, 0x49, 0x49, 0x49, 0x36),
    (0x06, 0x49, 0x49, 0x29, 0x1E), (0x00, 0x00, 0x00), (0x00, 0x05, 0x03, 0x00), (0x00, 0x36, 0x36, 0x00),
    (0x08, 0x08, 0x08, 0x08, 0x08), (0x00, 0x60, 0x60, 0x00), (0x00, 0x50, 0x30, 0x00), (0x00, 0x5F, 0x00),
    (0x00, 0x1C, 0x22, 0x41), (0x41, 0x22, 0x1C, 0x00), (0x36, 0x49, 0x55, 0x22, 0x50)]))
COLORS = [(192, 57, 43), (41, 128, 185), (39, 174, 96), (142, 68, 173), (211, 84, 0), (22, 160, 133),
          (127, 140, 141), (44, 62, 80)]


def glyph_cols(text):
    cols = []
    for ch in text:
        cols += list(FONT.get(ch, FONT["?"])) + [0]
    return cols[:-1]


def text_png(w, h, blocks, top, bottom):
    """RGBA PNG w x h: vertical gradient top -> bottom, plus centred text lines blocks = [(text, scale, y, rgba)]."""
    runs = {}  # pixel row -> [(x0, x1, rgba)]
    for text, s, y0, fg in blocks:
        cols = glyph_cols(text)
        x0 = (w - len(cols) * s) // 2
        for gy in range(7):
            on = [i for i, c in enumerate(cols) if (c >> gy) & 1]
            for y in range(y0 + gy * s, y0 + (gy + 1) * s):
                runs.setdefault(y, []).extend((x0 + i * s, x0 + (i + 1) * s, bytes(fg)) for i in on)
    raw = bytearray()
    for y in range(h):
        t = y / max(1, h - 1)
        row = bytearray(bytes(round(a + (b - a) * t) for a, b in zip(top, bottom)) * w)
        for xa, xb, fg in runs.get(y, ()):
            xa, xb = max(0, xa), min(w, xb)
            if xb > xa:
                row[xa * 4:xb * 4] = fg * (xb - xa)
        raw += b"\x00" + row

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b""))


def render_png(text, w, h, bg, fg):
    """RGBA PNG of size w x h, text centered in the bitmap font."""
    s = max(1, min(w * 4 // 5 // len(glyph_cols(text)), h * 3 // 5 // 7))
    return text_png(w, h, [(text, s, (h - 7 * s) // 2, fg)], bg, bg)


def poster_png(title, year, w, h, art=False):
    """Movie-poster look without PIL (ffmpeg here has no drawtext): gradient per title, wrapped title, year."""
    plain = unicodedata.normalize("NFD", title.replace("Œ", "OE").replace("œ", "oe").replace("’", "'"))
    plain = "".join(c for c in plain.upper() if c in FONT).split()
    hue = zlib.crc32(title.encode()) % 360 / 360
    top = [round(c * 255) for c in colorsys.hsv_to_rgb(hue, 0.55 if art else 0.7, 0.45 if art else 0.85)] + [255]
    bottom = [round(c * 255) for c in colorsys.hsv_to_rgb((hue + 0.1) % 1, 0.8, 0.12)] + [255]
    max_lines = 3 if art else 5
    for s in range(max(1, w // (40 if art else 30)), 0, -1):
        per = max(1, int(w * 0.88 + s) // (6 * s))
        lines = []
        for word in plain:
            while len(word) > per:
                lines, word = lines + [word[:per]], word[per:]
            if lines and len(lines[-1]) + 1 + len(word) <= per:
                lines[-1] += " " + word
            else:
                lines.append(word)
        if len(lines) <= max_lines and len(lines) * 9 * s <= h * 0.55:
            break
    lines = lines[:max_lines]
    y = int(h * 0.42) - len(lines) * 9 * s // 2
    blocks = [(line, s, y + i * 9 * s, (255, 255, 255, 255)) for i, line in enumerate(lines)]
    if year:
        ys = max(1, s * 2 // 3)
        blocks.append((str(year), ys, h - 7 * ys - h // 12, (235, 225, 200, 255)))
    return text_png(w, h, blocks, top, bottom)


def ensure_media():
    playlist = os.path.join(CACHE, "hls", "index.m3u8")
    if os.path.exists(playlist):
        return
    os.makedirs(os.path.dirname(playlist), exist_ok=True)
    print("fakeplex: generating test media once (ffmpeg)...", flush=True)
    for word, out, hz in (("DIRECT", "direct.mp4", 440), ("TRANSCODE", "transcode.mkv", 880)):
        label = os.path.join(CACHE, word + ".png")
        with open(label, "wb") as f:
            f.write(render_png(word, 1100, 180, (0, 0, 0, 170), (255, 255, 255, 255)))
        # testsrc burns in a running seconds counter; the label goes on top.
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=1280x720:rate=25:duration=60",
                        "-i", label, "-f", "lavfi", "-i", f"sine=frequency={hz}:duration=60",
                        "-filter_complex", "[0:v][1:v]overlay=(W-w)/2:30", "-c:v", "libx264", "-profile:v", "high",
                        "-level", "4.1", "-pix_fmt", "yuv420p", "-preset", "veryfast", "-g", "100", "-keyint_min", "100",
                        "-sc_threshold", "0", "-c:a", "aac", "-b:a", "128k"]
                       + (["-movflags", "+faststart"] if out.endswith(".mp4") else []) + [os.path.join(CACHE, out)],
                       check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", os.path.join(CACHE, "transcode.mkv"), "-c", "copy",
                    "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod",
                    "-hls_segment_filename", os.path.join(CACHE, "hls", "seg%03d.ts"), playlist], check=True)


# --- fixtures
ITEMS, CHILDREN, PARTS = {}, {}, {}
LANG = {"fre": "Français", "eng": "Anglais"}


def media(rk, container="mp4", video=None, audio=(("aac", "fre", None),), subs=()):
    v = dict(id=rk * 10, streamType=1, index=0, codec="h264", bitDepth=8, profile="high", level=41,
             width=1280, height=720, displayTitle="720p (H.264)")
    v.update(video or {})
    streams = [v]
    for i, (codec, lang, profile) in enumerate(audio):
        streams.append(dict(id=rk * 10 + 1 + i, streamType=2, index=1 + i, codec=codec, languageCode=lang, language=LANG[lang],
                            channels=6 if codec == "dca" else 2, selected=i == 0,
                            displayTitle=f"{LANG[lang]} ({codec.upper()})", **({"profile": profile} if profile else {})))
    for j, (codec, lang) in enumerate(subs):
        streams.append(dict(id=rk * 10 + 5 + j, streamType=3, index=1 + len(audio) + j, codec=codec,
                            languageCode=lang, displayTitle=f"{LANG[lang]} ({codec.upper()})"))
    # Every part serves the same mp4 bytes, so its key ends in .mp4 whatever the declared container.
    part = dict(id=rk, key=f"/library/parts/{rk}/1700000000/file.mp4", container=container, duration=DURATION,
                size=4000000, Stream=streams)
    return [dict(id=rk, container=container, videoCodec=v["codec"], audioCodec=audio[0][0], width=v["width"],
                 height=v["height"], videoResolution=str(v["height"]), bitrate=4000, duration=DURATION, Part=[part])]


WHO = ["Une institutrice à la retraite", "Un jeune boulanger lyonnais", "Deux sœurs que tout oppose",
       "Un commissaire désabusé", "Une violoniste prodige", "Un ancien boxeur", "Une famille de vignerons",
       "Un journaliste parisien", "Une adolescente rebelle", "Un pilote de l'Aéropostale", "Un chef étoilé en crise",
       "Une avocate obstinée", "Un facteur rêveur"]
WHERE = ["à Marseille", "dans un village du Jura", "sur la côte bretonne", "à Montmartre", "dans les Alpes",
         "à Bordeaux", "sur une péniche du canal du Midi", "dans le Paris des années 60", "à Lille", "en Camargue",
         "dans une station balnéaire normande"]
WHAT = ["découvre un secret de famille enfoui depuis la guerre",
        "se lance dans une course contre la montre pour sauver son commerce",
        "voit sa vie bouleversée par l'arrivée d'un mystérieux voisin",
        "enquête sur une série de disparitions inexpliquées",
        "doit renouer avec un père perdu de vue depuis vingt ans", "prépare en secret le concours de sa vie",
        "tente de réunir une bande d'amis d'enfance", "hérite d'un hôtel au bord de la faillite"]
TONE = ["Une comédie tendre et lumineuse.", "Un drame intimiste porté par des comédiens remarquables.",
        "Un polar haletant aux dialogues ciselés.", "Une chronique douce-amère sur le temps qui passe.",
        "Une aventure pleine de rebondissements.", "Un film choral drôle et émouvant."]
EP_TITLES = ["Le retour", "Fausses pistes", "La nuit des aveux", "Sous la surface", "Le choix", "Tempête",
             "Les absents", "Point de non-retour", "Héritage"]


def blurb(rk):
    return (f"{WHO[rk % len(WHO)]} {WHERE[rk // 3 % len(WHERE)]} {WHAT[rk // 7 % len(WHAT)]}. "
            f"{TONE[rk // 11 % len(TONE)]}")


def add(rk, kind, title, parent=None, minutes=None, **extra):
    it = dict(ratingKey=str(rk), key=f"/library/metadata/{rk}", type=kind, title=title, year=1950 + rk % 70,
              summary=blurb(rk),
              thumb=f"/library/metadata/{rk}/thumb/1700000000", art=f"/library/metadata/{rk}/art/1700000000",
              addedAt=1700000000 + rk * 60)
    if kind in ("movie", "episode"):
        # Plausible durations on screen; every file still plays the same 60 s test video (DURATION).
        minutes = minutes or (85 + rk * 37 % 61 if kind == "movie" else 42 + rk * 7 % 14)
        it.update(duration=minutes * 60000, Media=media(rk))
    it.update(extra)
    it = {k: v for k, v in it.items() if v is not None}
    for m in it.get("Media", []):
        m["duration"] = it["duration"]
        for part in m["Part"]:
            part["duration"] = it["duration"]
    ITEMS[str(rk)] = it
    if parent:
        CHILDREN.setdefault(str(parent), []).append(str(rk))
    return it


add(1001, "movie", "Le Fabuleux Destin d'Amélie Poulain", minutes=122, year=2001,  # H.264/AAC mp4: direct play
    summary="À Montmartre, une serveuse rêveuse décide de faire en secret le bonheur des gens qui l'entourent, "
            "au risque d'oublier le sien. Un conte moderne plein de fantaisie.")
add(1002, "movie", "Les Évadés de la planète Rouge (4K HDR)", minutes=138, year=2023, Media=media(1002, "mkv", dict(
    codec="hevc", bitDepth=10, profile="main 10", level=153, width=3840, height=2160, displayTitle="4K (HEVC Main 10)")),
    summary="En 2087, cinq mineurs condamnés aux travaux forcés sur Mars préparent une évasion insensée à bord "
            "d'une navette de ravitaillement. Une odyssée spatiale spectaculaire.")
add(1003, "movie", "La Cité de la peur : édition spéciale", minutes=93, year=1994, Media=media(
    1003, "mkv", audio=(("aac", "fre", None), ("dca", "eng", "dts")), subs=(("srt", "fre"), ("pgs", "eng"))),
    summary="Pendant le Festival de Cannes, l'attachée de presse d'un film d'horreur fauché voit dans une série "
            "de meurtres l'occasion rêvée d'en faire la promotion. Une comédie absurde devenue culte.")
# In progress at 41 %: TrueHD forces a transcode, and transcodes ignore offset, so resuming plays the 60 s video.
add(1004, "movie", "La Grande Vadrouille", minutes=132, year=1966, viewOffset=3247200,
    Media=media(1004, "mkv", audio=(("truehd", "fre", None),)),
    summary="En 1942, un chef d'orchestre et un peintre en bâtiment aident trois aviateurs anglais à traverser "
            "la France occupée jusqu'en zone libre. Un classique de la comédie française.")
add(1005, "movie", "Les Parapluies de Cherbourg", minutes=91, year=1964, thumb=None, art=None,
    summary="À Cherbourg, la fille d'une marchande de parapluies et un jeune garagiste s'aiment, mais la guerre "
            "d'Algérie va les séparer. Un drame romantique entièrement chanté.")
add(1006, "movie", "Il était une fois à Château-Thierry : la très longue épopée estivale d'Hélène, "
                   "de Gaël et de Françoise (version intégrale restaurée)", minutes=168, year=2019,
    summary="Le temps d'un été dans l'Aisne, trois amis d'enfance rénovent la maison familiale et règlent de "
            "vieux comptes. Une fresque tendre, ici dans sa version longue restaurée.")
WORDS = ["À bout de souffle", "Bienvenue à Gérardmer", "Ça tourne", "Désirs d'été", "Élégie de Noël",
         "Fièvre à Pâques", "Garçon manqué", "Hôtel du Nord", "Île déserte", "Jeux interdits", "Kermesse héroïque",
         "L'Écume des jours", "Mélodie en sous-sol", "Nuit étoilée", "Œil pour œil", "Pépé le Moko",
         "Quai des brumes", "Rêves de cinéma", "Sœurs de cœur", "Tête de mule", "Un été à Saint-Tropez",
         "Vénus beauté", "Week-end à Zuydcoote", "Xénia", "Yeux sans visage", "Zéro de conduite"]
for n in range(119):
    add(1007 + n, "movie", f"{WORDS[n % len(WORDS)]} {n // len(WORDS) + 1}")

SHOW = "Les Chroniques de l'Été"
add(2001, "show", SHOW, key="/library/metadata/2001/children", childCount=2, leafCount=16, year=2021,
    summary="Chaque été, une bande d'amis se retrouve dans une petite ville au bord de l'écluse. Entre premières "
            "amours et vieux secrets, rien ne se passe jamais comme prévu.")
for season in (1, 2):
    srk = 2100 + season
    add(srk, "season", f"Saison {season}", parent=2001, index=season, parentRatingKey="2001", parentTitle=SHOW,
        key=f"/library/metadata/{srk}/children", leafCount=8, year=2020 + season)
    for ep in range(1, 9):
        erk = 2200 + (season - 1) * 8 + ep
        add(erk, "episode", f"Épisode {ep} : le secret de l'écluse n°{ep}", parent=srk, index=ep, parentIndex=season,
            parentRatingKey=str(srk), grandparentRatingKey="2001", grandparentTitle=SHOW, year=2020 + season,
            grandparentThumb="/library/metadata/2001/thumb/1700000000",
            summary=f"Saison {season}, épisode {ep}. {blurb(erk)}")
# In progress at 40 %, HEVC so it resumes through a transcode (see 1004).
ITEMS["2203"].update(viewOffset=1104000, Media=media(2203, "mkv", dict(
    codec="hevc", profile="main", level=120, width=1920, height=1080, displayTitle="1080p (HEVC)")))
ITEMS["2203"]["Media"][0]["duration"] = ITEMS["2203"]["Media"][0]["Part"][0]["duration"] = ITEMS["2203"]["duration"]

# More shows so the "Séries" rows look like a real library: (title, year, summary, seasons, episodes per season).
for i, (title, year, summary, n_seasons, n_eps) in enumerate([
        ("Brigade du Vieux-Port", 2018, "À Marseille, une brigade de police atypique résout les affaires les plus "
         "étranges de la cité phocéenne, entre calanques et quartiers nord.", 3, 8),
        ("Les Vignes de Saint-Aubin", 2016, "Une famille de vignerons bourguignons se déchire autour de l'héritage "
         "du domaine, le temps des vendanges.", 2, 6),
        ("Urgences Lariboisière", 2020, "Le quotidien intense d'une équipe d'internes aux urgences d'un grand "
         "hôpital parisien.", 2, 8),
        ("Le Dernier Phare", 2022, "Sur une île bretonne coupée du monde, la gardienne d'un phare reçoit des "
         "messages venus d'un autre temps.", 1, 6),
        ("Les Toqués de Lyon", 2019, "Un jeune chef reprend le bouchon lyonnais de son grand-père et se bat pour "
         "le sauver de la faillite.", 2, 7)], start=1):
    show_rk = 3000 + 100 * i
    add(show_rk, "show", title, key=f"/library/metadata/{show_rk}/children", childCount=n_seasons,
        leafCount=n_seasons * n_eps, year=year, summary=summary)
    for season in range(1, n_seasons + 1):
        srk = show_rk + 10 * season
        add(srk, "season", f"Saison {season}", parent=show_rk, index=season, parentRatingKey=str(show_rk),
            parentTitle=title, key=f"/library/metadata/{srk}/children", leafCount=n_eps, year=year + season - 1)
        for ep in range(1, n_eps + 1):
            erk = srk + ep
            add(erk, "episode", f"{EP_TITLES[(season * 3 + ep) % len(EP_TITLES)]}", parent=srk, index=ep,
                parentIndex=season, parentRatingKey=str(srk), grandparentRatingKey=str(show_rk),
                grandparentTitle=title, grandparentThumb=f"/library/metadata/{show_rk}/thumb/1700000000",
                year=year + season - 1, summary=f"Saison {season}, épisode {ep}. {blurb(erk)}")
SECTIONS = {"1": [rk for rk, it in ITEMS.items() if it["type"] == "movie"],
            "2": [rk for rk, it in ITEMS.items() if it["type"] == "show"], "3": []}
DIRECTORIES = [dict(key="1", type="movie", title="Films", agent="tv.plex.agents.movie"),
               dict(key="2", type="show", title="Séries", agent="tv.plex.agents.series"),
               dict(key="3", type="artist", title="Musique", agent="tv.plex.agents.music")]
PARTS = {p["id"]: p for it in ITEMS.values() for m in it.get("Media", []) for p in m["Part"]}

# ---- text subtitles drawn by the app (app/plex/Subs.js), begin ----
# Episodes of SHOW: an embedded SRT (fre, no key) and an external SRT sidecar (eng, key /library/streams/<id>).
SUB_CUES = [(1000, 4000, "<i>Bonjour</i> &amp; bienvenue à l'écluse"), (5000, 8000, "{\\an8}Deuxième réplique")]
for _rk in CHILDREN["2101"] + CHILDREN["2102"]:
    _st = PARTS[int(_rk)]["Stream"]
    _st.append(dict(id=int(_rk) * 10 + 7, streamType=3, index=len(_st), codec="srt", languageCode="fre",
                    displayTitle="Français (SRT)"))
    _st.append(dict(id=int(_rk) * 10 + 8, key=f"/library/streams/{int(_rk) * 10 + 8}", streamType=3, codec="srt",
                    languageCode="eng", displayTitle="Anglais (SRT externe)"))


def sub_text(vtt, lang):
    """SUB_CUES as WebVTT, or as SRT with a BOM and CRLF; each line ends with the stream language."""
    def ts(ms):
        return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02}{'.' if vtt else ','}{ms % 1000:03}"
    blocks = "\n".join(f"{i}\n{ts(s)} --> {ts(e)}\n{t} ({lang})\n" for i, (s, e, t) in enumerate(SUB_CUES, 1))
    return "WEBVTT\n\n" + blocks if vtt else "\ufeff" + blocks.replace("\n", "\r\n")
# ---- text subtitles drawn by the app, end ----


def leaves(rk):
    """Episodes under a show/season; a movie or an episode is its own leaf."""
    kids = CHILDREN.get(rk)
    return [e for k in kids for e in leaves(k)] if kids else [rk]


def tree(rk):
    return [rk] + [d for k in CHILDREN.get(rk, []) for d in tree(k)]


SECTION_OF = {rk: key for key, tops in SECTIONS.items() for top in tops for rk in tree(top)}  # part id == ratingKey


GENRES = {100 + i: t for i, t in enumerate(["Action", "Animation", "Comédie", "Drame", "Policier", "Romance",
                                            "Science-fiction", "Thriller"])}
for _rk, _it in ITEMS.items():
    _n = int(_rk)
    _it.setdefault("originallyAvailableAt", f"{_it['year']}-{_n % 12 + 1:02d}-{_n % 28 + 1:02d}")
    if _it["type"] in ("movie", "show"):
        _it.setdefault("duration", 45 * 60000)  # shows: typical episode length
        _it["rating"] = round(4 + _n * 37 % 60 / 10, 1)
        _it["Genre"] = [dict(id=g, filter=f"genre={g}", tag=GENRES[g])
                        for g in sorted({100 + _n % 8, 100 + _n // 8 % 8})]
# Watched: a third of the movies, all of "Le Dernier Phare", season 1 of "Brigade du Vieux-Port", 2 episodes of 2001.
for _rk in ([r for r in SECTIONS["1"] if int(r) % 3 == 0 and "viewOffset" not in ITEMS[r]]
            + leaves("3400") + leaves("3110") + ["2201", "2202"]):
    ITEMS[_rk].update(viewCount=1, lastViewedAt=1710000000 + int(_rk))


def view(it, streams=False):
    """Response copy: show/season watch counts come from the episodes; list calls omit Stream, like the real PMS."""
    with LOCK:
        it = json.loads(json.dumps(it))
        if it["type"] in ("show", "season"):
            eps = [ITEMS[e] for e in leaves(it["ratingKey"])]
            it.update(leafCount=len(eps), viewedLeafCount=sum(1 for e in eps if e.get("viewCount")))
    for m in it.get("Media", []) if not streams else ():
        for p in m["Part"]:
            p.pop("Stream", None)
    return it


def sort_key(title):
    """Case and accent insensitive form, used for titleSort and search."""
    title = title.replace("Œ", "OE").replace("œ", "oe").replace("’", "'")
    return unicodedata.normalize("NFD", title).encode("ascii", "ignore").decode().casefold()


SORTABLE = {"titleSort", "addedAt", "year", "originallyAvailableAt", "rating", "audienceRating", "userRating",
            "duration", "lastViewedAt", "episode.addedAt", "unviewedLeafCount"}
# Exact params of docs/plex-library-filters.md: movies use unwatched/inProgress, shows the episode-based ones.
FILTERS = {"unwatched": lambda it: not it.get("viewCount"),
           "inProgress": lambda it: bool(it.get("viewOffset")),
           "unwatchedLeaves": lambda it: any(not ITEMS[e].get("viewCount") for e in leaves(it["ratingKey"])),
           "episode.inProgress": lambda it: any(ITEMS[e].get("viewOffset") for e in leaves(it["ratingKey"]))}


def sort_value(it, field):
    if field == "titleSort":
        return sort_key(it["title"])
    if field == "episode.addedAt":
        return max(ITEMS[e]["addedAt"] for e in leaves(it["ratingKey"]))
    if field == "unviewedLeafCount":
        return sum(1 for e in leaves(it["ratingKey"]) if not ITEMS[e].get("viewCount"))
    v = it.get(field)
    return (v is not None, v or 0)


def mc(**fields):
    return {"MediaContainer": fields}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, code, body=b"", ctype="application/json"):
        if not isinstance(body, bytes):
            with LOCK:
                body = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype + ("; charset=utf-8" if "json" in ctype else ""))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, ctype):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        rng = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
        if rng and rng[1]:
            start, end = int(rng[1]), min(int(rng[2] or end), end)
        elif rng and rng[2]:
            start = max(0, size - int(rng[2]))
        if start > end:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        self.send_response(206 if rng else 200)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if rng:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                data = f.read(min(1 << 16, left))
                if not data:
                    break
                self.wfile.write(data)
                left -= len(data)

    def do_GET(self):
        try:
            self.route()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    do_POST = do_PUT = do_DELETE = do_GET

    def route(self):
        url = urlsplit(self.path)
        p, q, cmd = url.path, dict(parse_qsl(url.query, keep_blank_values=True)), self.command
        if int(self.headers.get("Content-Length") or 0):
            self.rfile.read(int(self.headers["Content-Length"]))
        if p in ("/_log", "/_log/clear"):
            with LOCK:
                if cmd == "POST":
                    LOG.clear()
                return self.send(200, LOG)
        with LOCK:
            LOG.append({"method": cmd, "path": p, "query": q})

        token = q.get("X-Plex-Token") or self.headers.get("X-Plex-Token")
        if p.startswith("/api/v2/"):
            home = p == "/api/v2/resources" or p.startswith("/api/v2/home/")
            need = {USER_TOKEN} | PROFILE_TOKENS if home else None
        elif p == "/identity" or p.startswith("/users/") or "/transcode/universal/session/" in p:
            need = None  # HLS variant/segment URLs are relative to start.m3u8, so they lose its query token
        else:
            need = PMS_TOKENS
        if need and token not in need:
            return self.send(401, {"error": "Unauthorized"})
        allowed = ALLOWED.get(TOKEN_PROFILE.get(token)) if need is PMS_TOKENS else None
        visible = lambda rk: allowed is None or SECTION_OF.get(rk) in allowed  # noqa: E731
        if allowed is not None:  # any item (metadata, part, scrobble key, transcode path, poster url) or section
            keys = re.findall(r"/library/(?:metadata|parts)/(\d+)", " ".join([p, *q.values()]))
            keys += [q[k] for k in ("key", "ratingKey") if k in q]
            secs = set(re.findall(r"/library/sections/(\w+)", p))
            if not all(map(visible, keys)) or secs - allowed:
                return self.send(401, {"error": "Unauthorized"})

        # plex.tv
        if p == "/api/v2/pins" and cmd == "POST":
            with LOCK:
                pin_id = 1000 + len(PINS)
                PINS[pin_id] = (time.time(), "".join(secrets.choice("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") for _ in "1234"))
            return self.send(201, self.pin(pin_id))
        if m := re.fullmatch(r"/api/v2/pins/(\d+)", p):
            return self.send(200, self.pin(int(m[1]))) if int(m[1]) in PINS else self.send(404, {"error": "Not Found"})
        if p == "/api/v2/home/users":
            return self.send(200, {"id": 1, "name": "Maison de test", "users": [self.home_user(u) for u in PROFILES]})
        if m := re.fullmatch(r"/api/v2/home/users/(\w+)/switch", p):
            u = next((u for u in PROFILES if u["uuid"] == m[1]), None)
            if not u or cmd != "POST":
                return self.send(404, {"error": "Not Found"})
            if u["protected"] and q.get("pin") != "1234":
                return self.send(403, {"errors": [{"code": 1041, "message": "Invalid PIN"}]})
            return self.send(201, dict(self.home_user(u), authToken="fake-token-" + u["uuid"]))
        if m := re.fullmatch(r"/users/(\w+)/avatar", p):
            u = next((u for u in PROFILES if u["uuid"] == m[1]), None)
            return self.send(200, render_png(u["title"][0], 200, 200, COLORS[u["id"]] + (255,), (255,) * 4),
                             "image/png") if u else self.send(404, {"error": "Not Found"})
        if p == "/api/v2/resources":
            port = self.server.server_address[1]
            return self.send(200, [
                {"name": "Serveur de test (Salon)", "product": "Plex Media Server", "provides": "server",
                 "clientIdentifier": MACHINE_ID, "accessToken": SERVER_TOKENS[TOKEN_PROFILE[token]], "owned": True,
                 "presence": True, "httpsRequired": False, "publicAddressMatches": True, "relay": True, "connections": [
                     # No real plex.direct names: probing them would hit the internet. https on this http port fails fast.
                     {"protocol": "https", "address": "127.0.0.1", "port": port, "uri": f"https://127.0.0.1:{port}",
                      "local": True, "relay": False, "IPv6": False},
                     {"protocol": "https", "address": "127.0.0.1", "port": 1, "uri": "https://127.0.0.1:1",
                      "local": False, "relay": True, "IPv6": False}]},
                {"name": "iPhone", "product": "Plex for iOS", "provides": "client,player", "clientIdentifier": "phone",
                 "connections": []}])

        # Plex Media Server
        if p == "/identity":
            return self.send(200, mc(size=0, machineIdentifier=MACHINE_ID, version="1.40.0.0000-fake"))
        if p == "/library/sections":
            dirs = [d for d in DIRECTORIES if allowed is None or d["key"] in allowed]
            return self.send(200, mc(size=len(dirs), Directory=dirs))
        if m := re.fullmatch(r"/library/sections/(\w+)/all", p):
            return self.section(m[1], q)
        if m := re.fullmatch(r"/library/sections/(\w+)/(genre|decade)", p):
            items = [ITEMS[rk] for rk in SECTIONS.get(m[1], [])]
            if m[2] == "genre":
                vals = sorted({(g["tag"], g["id"]) for it in items for g in it["Genre"]})
                dirs = [dict(fastKey=f"/library/sections/{m[1]}/all?genre={k}", key=str(k), title=t, type="genre")
                        for t, k in vals]
            else:
                dirs = [dict(fastKey=f"/library/sections/{m[1]}/all?decade={d}", key=str(d), title=f"{d}s")
                        for d in sorted({it["year"] // 10 * 10 for it in items}, reverse=True)]
            # The real PMS omits an empty list instead of sending [].
            return self.send(200, mc(size=len(dirs), content="secondary", **({"Directory": dirs} if dirs else {})))
        if p == "/hubs/search":
            needle = sort_key(q.get("query", "")).strip()
            limit = int(q["limit"]) if q.get("limit", "").isdigit() else 30
            hubs = []
            for kind, title in (("show", "Séries"), ("episode", "Épisodes"), ("movie", "Films")):
                found = [it for it in ITEMS.values() if needle and it["type"] == kind
                         and needle in sort_key(it["title"]) and visible(it["ratingKey"])][:limit]
                hubs.append(dict(hubIdentifier=kind, type=kind, title=title, size=len(found),
                                 **({"Metadata": [view(it) for it in found]} if found else {})))
            return self.send(200, mc(size=len(hubs), Hub=hubs))
        if p in ("/:/scrobble", "/:/unscrobble"):
            it = ITEMS.get(q.get("key", ""))
            if not it:
                return self.send(404, {"error": "Not Found"})
            if q.get("identifier") != "com.plexapp.plugins.library":
                return self.send(400, {"error": "Bad Request"})
            with LOCK:
                for rk in leaves(it["ratingKey"]):
                    ITEMS[rk].pop("viewOffset", None)
                    if p == "/:/scrobble":
                        ITEMS[rk].update(viewCount=1, lastViewedAt=int(time.time()))
                    else:
                        ITEMS[rk].pop("viewCount", None)
            return self.send(200)
        if p == "/actions/removeFromContinueWatching" and cmd == "PUT":
            if q.get("ratingKey") not in ITEMS:
                return self.send(404, {"error": "Not Found"})
            with LOCK:
                HIDDEN.add(q["ratingKey"])
            return self.send(200)
        if (m := re.fullmatch(r"/library/metadata/(\d+)/refresh", p)) and cmd == "PUT":
            if m[1] not in ITEMS:
                return self.send(404, {"error": "Not Found"})
            with LOCK:
                ITEMS[m[1]]["updatedAt"] = int(time.time())
            return self.send(200)
        if p == "/hubs/continueWatching":
            items = [view(it) for it in ITEMS.values()
                     if it.get("viewOffset") and it["ratingKey"] not in HIDDEN and visible(it["ratingKey"])]
            return self.send(200, mc(size=1, Hub=[dict(hubIdentifier="home.continue", key="/hubs/home/continueWatching",
                                                       title="Reprendre", type="mixed", size=len(items), Metadata=items)]))
        if m := re.fullmatch(r"/library/metadata/(\d+)", p):
            it = ITEMS.get(m[1])
            return self.send(200, mc(size=1, Metadata=[view(it, True)])) if it else self.send(404, {"error": "Not Found"})
        if m := re.fullmatch(r"/library/metadata/(\d+)/children", p):
            if m[1] not in ITEMS:
                return self.send(404, {"error": "Not Found"})
            kids = [view(ITEMS[rk]) for rk in CHILDREN.get(m[1], [])]
            return self.send(200, mc(size=len(kids), Metadata=kids))
        if p == "/photo/:/transcode":
            return self.send(200, self.poster(q), "image/png")
        if (m := re.fullmatch(r"/library/parts/(\d+)", p)) and cmd == "PUT":
            part = PARTS.get(int(m[1]))
            if not part:
                return self.send(404, {"error": "Not Found"})
            with LOCK:  # the selection is stored server-side, as on a real PMS
                for s in part["Stream"]:
                    field = {2: "audioStreamID", 3: "subtitleStreamID"}.get(s["streamType"])
                    if field in q:
                        s["selected"] = str(s["id"]) == q[field]
            return self.send(200)
        if re.fullmatch(r"/library/parts/\d+/\d+/file\.\w+", p):
            return self.send_file(os.path.join(CACHE, "direct.mp4"), "video/mp4")
        if p == "/:/timeline":
            it, t = ITEMS.get(q.get("ratingKey", "")), int(q.get("time") or 0)
            if it and t:
                with LOCK:
                    HIDDEN.discard(it["ratingKey"])  # playing again puts it back in the continue hub, as on Plex
                    if t >= 0.9 * it.get("duration", DURATION):
                        it.pop("viewOffset", None)
                        it.setdefault("viewCount", 1)
                    else:
                        it["viewOffset"] = t
            return self.send(200, mc(size=0))
        # A session opened by a decision, 25 % converted from its start offset (maxOffsetAvailable 0, as seen on http).
        if m := re.fullmatch(r"/transcode/sessions/([^/]+)", p):
            with LOCK:
                known = m[1] in DECIDED
            if not known:
                return self.send(404, {"error": "Not Found"})
            return self.send(200, mc(size=1, TranscodeSession=[dict(key=m[1], progress=25.0, maxOffsetAvailable=0.0,
                                                                     complete=False, throttled=True)]))
        # Transcodes ignore `offset` (the rendition always starts at 0); it stays visible in /_log.
        if p == "/video/:/transcode/universal/start.m3u8":
            body = ("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720\n"
                    f"session/{q.get('session', 'none')}/base/index.m3u8\n")
            return self.send(200, body.encode(), "application/vnd.apple.mpegurl")
        if m := re.fullmatch(r"/video/:/transcode/universal/session/[^/]+/base/(index\.m3u8|seg\d+\.ts)", p):
            return self.send_file(os.path.join(CACHE, "hls", m[1]),
                                  "application/vnd.apple.mpegurl" if m[1].endswith("m3u8") else "video/mp2t")
        if p == "/video/:/transcode/universal/start.mkv":
            return self.send_file(os.path.join(CACHE, "transcode.mkv"), "video/x-matroska")
        if p == "/video/:/transcode/universal/decision":
            direct = q.get("directPlay") == "1"
            with LOCK:
                DECIDED.add(q.get("session", ""))
            return self.send(200, mc(size=1, generalDecisionCode=1000 if direct else 1001,
                                     generalDecisionText="Direct play OK." if direct else "Direct play not available; Conversion OK.",
                                     directPlayDecisionCode=1000 if direct else 3000, transcodeDecisionCode=1001))
        if p in ("/video/:/transcode/universal/stop", "/video/:/transcode/universal/ping"):
            return self.send(200)
        # ---- download queue: copies Plex converts for the Freebox (Plex.convert), begin ----
        # One queue (id 1). An item is "processing" at 40 % on its first status read, then "available".
        if p.startswith("/downloadQueue") and self.headers.get("X-Plex-Platform") != "Generic" and not p.endswith("/media"):
            return self.send(400, {"error": "Bad Request"})  # like the real PMS for transcode requests
        if p == "/downloadQueue" and cmd == "POST":
            return self.send(200, mc(size=1, DownloadQueue=[dict(id=1, status="available", itemCount=len(QUEUE))]))
        if p == "/downloadQueue/1/add" and cmd == "POST":
            if not re.fullmatch(r"/library/metadata/\d+", q.get("keys", "")) or q.get("keys") != q.get("path"):
                return self.send(400, {"error": "Bad Request"})
            with LOCK:
                i = max(QUEUE, default=0) + 1
                QUEUE[i] = {"key": q["keys"], "polls": 0}
            return self.send(200, mc(size=1, AddedQueueItems=[dict(id=i, key=q["keys"])]))
        if m := re.fullmatch(r"/downloadQueue/1/items?/(\d+)(/media)?", p):
            with LOCK:
                it = QUEUE.get(int(m[1]))
                if it and cmd == "DELETE":
                    del QUEUE[int(m[1])]
                    return self.send(200)
                if it and m[2]:
                    ready = it["polls"] > 1
                elif it:
                    it["polls"] += 1
                    done = it["polls"] > 1
                    return self.send(200, mc(size=1, DownloadQueueItem=[dict(
                        id=int(m[1]), key=it["key"], status="available" if done else "processing",
                        TranscodeSession=dict(progress=100.0 if done else 40.0, complete=done))]))
            if not it:
                return self.send(404, {"error": "Not Found"})
            if not ready:
                return self.send(503, {"error": "Not ready"})
            return self.send_file(os.path.join(CACHE, "transcode.mkv"), "video/x-matroska")
        # ---- download queue, end ----
        # ---- text subtitles drawn by the app (app/plex/Subs.js), begin ----
        if m := re.fullmatch(r"/library/streams/(\d+)(?:\.\w+)?", p):
            with LOCK:
                s = next((s for part in PARTS.values() for s in part["Stream"] if str(s["id"]) == m[1]), None)
            if not s:
                return self.send(404, {"error": "Not Found"})
            if not s.get("key"):
                return self.send(501, {"error": "Not a sidecar subtitle"})  # embedded streams, as on a real PMS
            # Without encoding=utf-8 the file keeps its own charset (cp1252 here, so no BOM).
            text = sub_text(False, s["languageCode"])
            return self.send(200, text.encode() if q.get("encoding") == "utf-8" else text.lstrip("\ufeff").encode("cp1252"),
                             "application/x-subrip")
        if p in ("/subtitles/:/transcode/universal/start", "/video/:/transcode/universal/subtitles"):
            # The selected subtitle of the part (stored by PUT /library/parts), SRT from start, WebVTT from subtitles.
            m = re.fullmatch(r"/library/metadata/(\d+)", q.get("path", ""))
            part = PARTS.get(int(m[1])) if m else None
            s = next((s for s in part["Stream"] if s["streamType"] == 3 and s.get("selected")), None) if part else None
            with LOCK:
                known = q.get("session", "") in DECIDED
            if not q.get("session") or not s or not known:  # like the real PMS: a decision must open the session first
                return self.send(400, {"error": "Bad Request"})
            vtt = p.startswith("/video/")
            return self.send(200, sub_text(vtt, s["languageCode"]).encode(), "text/vtt" if vtt else "application/x-subrip")
        # ---- text subtitles drawn by the app, end ----
        # ---- online subtitle search (app/plex/SubtitleSearch.js), begin ----
        # GET: fixed fr/en results (2-letter language, a 3-letter one answers 500 like the real PMS). PUT key=…: the
        # chosen result becomes an external subtitle stream 1 s later (the real PMS answers before the file is there).
        if m := re.fullmatch(r"/library/metadata/(\d+)/subtitles", p):
            it = ITEMS.get(m[1])
            if not it or "Media" not in it:
                return self.send(404, {"error": "Not Found"})
            rk, name = int(m[1]), it.get("grandparentTitle", it["title"]).replace(" ", ".")

            def found(lang):
                code, label, base = {"fr": ("fre", "Français", 0), "en": ("eng", "English", 4)}[lang]
                return [dict(id=8000000 + rk * 10 + base + n, key=f"/library/streams/{8000000 + rk * 10 + base + n}",
                             streamType=3, codec="srt", languageCode=code, language=label, displayTitle=f"{label} (SRT)",
                             title=f"{name}.{rel}", providerTitle="OpenSubtitles", score=str(score),
                             hearingImpaired=hi, forced=False, perfectMatch=n == 0, sourceKey=f"fake-{lang}-{n}")
                        for n, (rel, score, hi) in enumerate([("1080p.WEB.H264-NOTGROUP", 812, False),
                                                              ("720p.HDTV.x264-SDH", 455, True),
                                                              ("FRENCH.WEBRip.x264-FAKE", 978, False),
                                                              ("DVDRip.XviD", 37, False)])]
            if cmd == "GET":
                lang = q.get("language", "")
                if len(lang) != 2:
                    return self.send(500, {"error": "bad language"})
                res = found(lang) if lang in ("fr", "en") else []
                return self.send(200, mc(size=len(res), **({"Stream": res} if res else {})))
            if cmd == "PUT":
                r = next((r for r in found("fr") + found("en") if r["key"] == q.get("key")), None)
                if not r:
                    return self.send(400, {"error": "Bad Request"})
                part = it["Media"][0]["Part"][0]

                def install():
                    with LOCK:
                        sid = 9000000 + rk * 100 + len(part["Stream"])
                        part["Stream"].append(dict(
                            id=sid, key=f"/library/streams/{sid}", streamType=3, index=len(part["Stream"]), codec="srt",
                            languageCode=r["languageCode"], language=r["language"], title=r["title"],
                            displayTitle=f"{LANG[r['languageCode']]} (SRT externe)", hearingImpaired=r["hearingImpaired"]))
                threading.Timer(1.0, install).start()
                return self.send(200)
        # ---- online subtitle search, end ----
        self.send(404, {"error": "Not Found"})

    def pin(self, pin_id):
        created, code = PINS[pin_id]
        return {"id": pin_id, "code": code, "product": "PerfPlay", "trusted": False, "expiresIn": 1800,
                "clientIdentifier": self.headers.get("X-Plex-Client-Identifier"),
                "authToken": USER_TOKEN if time.time() - created >= 3 else None}  # linked 3 s after creation

    def home_user(self, u):
        return dict(u, username=u["title"].lower(), hasPassword=u["protected"], guest=False,
                    restrictionProfile="little_kid" if u["restricted"] else None,
                    thumb=f"http://{self.headers.get('Host')}/users/{u['uuid']}/avatar")

    def section(self, key, q):
        items = sorted((ITEMS[rk] for rk in SECTIONS.get(key, [])), key=lambda it: sort_key(it["title"]))
        for name, pred in FILTERS.items():
            if name in q:
                items = [it for it in items if pred(it) == (q[name] == "1")]  # only the literal 1 is true
        if q.get("genre"):
            ids = set(q["genre"].split(","))  # a comma is OR
            items = [it for it in items if ids & {str(g["id"]) for g in it["Genre"]}]
        if "decade" in q:
            if not q["decade"].isdigit():
                return self.send(500, {"error": "bad decade"})
            items = [it for it in items if int(q["decade"]) <= it["year"] < int(q["decade"]) + 10]
        # Stable sorts, last key first, so "year:desc,titleSort" chains; titleSort is the tie-breaker.
        for spec in reversed((q.get("sort") or "titleSort").split(",")):
            field, *mods = spec.split(":")
            if field not in SORTABLE or not set(mods) <= {"asc", "desc", "nullsLast"}:
                return self.send(500, {"error": "unknown sort " + spec})  # the real PMS answers 500 too
            items.sort(key=lambda it: sort_value(it, field), reverse="desc" in mods)
        start = int(q.get("X-Plex-Container-Start") or 0)
        size = q.get("X-Plex-Container-Size")
        page = items[start:start + int(size)] if size is not None else items[start:]
        self.send(200, mc(size=len(page), totalSize=len(items), offset=start, Metadata=[view(it) for it in page]))

    def poster(self, q):
        w = min(max(int(float(q.get("width") or 300)), 16), 1920)
        h = min(max(int(float(q.get("height") or 450)), 16), 1920)
        url = q.get("url", "")
        m = re.search(r"/library/metadata/(\d+)/", url)
        it = ITEMS.get(m[1]) if m else None
        art = "/art/" in url
        key = (it["ratingKey"] if it else "?", w, h, art)
        if key not in POSTERS:
            POSTERS[key] = (poster_png(it["title"], it.get("year"), w, h, art) if it
                            else render_png("?", w, h, (90, 90, 90, 255), (255, 255, 255, 255)))
        return POSTERS[key]


def main():
    ap = argparse.ArgumentParser(description="Fake plex.tv + Plex Media Server for PerfPlay tests")
    ap.add_argument("--port", type=int, default=32400)
    port = ap.parse_args().port
    ensure_media()
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(f"fakeplex: http://127.0.0.1:{port} (plex.tv + PMS; request log at /_log)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
