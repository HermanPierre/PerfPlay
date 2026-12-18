.pragma library
.import "Subs.js" as Subs
// All Plex HTTP for PerfPlay. API contract: docs/architecture.md; endpoints: docs/plex-api.md.

var BROWSE_MS = 10000, PROBE_MS = 4000;
var SUBS_MS = 120000;   // an embedded subtitle is extracted by the server, which reads the whole file first
var DIRECT_CONTAINERS = ["mkv", "mp4", "mov", "ts", "mpegts", "avi"];
var DIRECT_AUDIO = ["aac", "ac3", "eac3", "mp3", "flac", "vorbis"];
// Player model, from fbx.system Device.model (main.qml). Révolution (fbx6hd, Atom CE4100): H.264 up to 1080p and level
// 4.1, MPEG-2, VC-1, MPEG-4. Devialet / One (fbx7hd-delta, fbx7hd: Snapdragon 835, 4K HDR10): H.264 up to level 5.1,
// HEVC and VP9 (10-bit too) up to 4K; the old codecs are left to Plex (not checked on that chip). Any other model:
// Révolution rules. playerSafe: a direct play was refused, so only what every Freebox Player decodes (the TV format):
// H.264 up to 1080p 8-bit level 4.1 with AAC or AC3; anything else goes through Plex.
var player4k = false, playerSafe = false;
// Subtitle codecs the app draws itself (Subs.js); image ones (pgs, vobsub, dvb...) stay burned by the server.
var TEXT_SUBS = ["srt", "subrip", "ass", "ssa", "webvtt", "vtt", "mov_text", "tx3g", "text", "smi", "sami"];

var cfg = {};
var clientId = "", userToken = "", server = null, profile = "";
var hlsBroken = false;
var pending = [];     // cancel functions of in-flight requests
var trackPrefs = {};  // profile|showKey -> {a: audio language, s: subtitle language or null = none, f: forced}
var qualityPrefs = {}; // profile|showKey or profile|movieKey -> quality cap in kb/s chosen in the player
var downloads = {};   // "<server id, 8 chars>-<ratingKey>" -> base64 folder path of the offline copy (Disk.qml syncs it)
var downloading = {}; // same tag -> true while the copy is still coming (download or Plex conversion): yellow badge
var conversions = {}; // same tag -> {q, i, dl} Plex download-queue item still converting (dl: handed to the Freebox)
var selections = {};  // partId -> {2: audioStreamID, 3: subtitleStreamID} from the last selectStreams()

function uuid() {
    return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, function (c) {
        var r = Math.random() * 16 | 0;
        return (c === "x" ? r : (r & 3 | 8)).toString(16);
    });
}

// Also encodes ( ) * which Plex wants escaped in X-Plex-Client-Profile-Extra.
function qs(params) {
    var out = [];
    for (var k in params)
        if (params[k] !== undefined && params[k] !== null)
            out.push(k + "=" + encodeURIComponent(params[k]).replace(/[!'()*]/g, function (c) {
                return "%" + c.charCodeAt(0).toString(16).toUpperCase();
            }));
    return out.join("&");
}

function clientParams(platform) {
    return {
        "X-Plex-Product": "PerfPlay",
        "X-Plex-Version": "1.0",
        "X-Plex-Platform": platform || "Freebox",
        "X-Plex-Device": "Freebox Player",
        "X-Plex-Device-Name": "Freebox Player",
        "X-Plex-Client-Identifier": clientId
    };
}

function httpError(status) {
    if (status === 0) return "Serveur injoignable. Vérifiez la connexion réseau.";
    if (status === 401) return "Accès refusé : reconnectez-vous à Plex.";
    if (status === 404 || status === 410) return "Élément introuvable sur le serveur.";
    if (status === 503) return "Le serveur Plex démarre, réessayez dans un instant.";
    return "Erreur du serveur Plex (code " + status + ").";
}

// raw: the body is handed over as text (subtitle files) instead of being parsed as JSON.
function request(method, url, token, timeoutMs, cb, platform, raw) {
    var xhr = new XMLHttpRequest(), done = false, timer = null;
    function cancel() {
        done = true;
        if (timer) cfg.clearTimeout(timer);
        var i = pending.indexOf(abort);
        if (i >= 0) pending.splice(i, 1);
    }
    function abort() {
        cancel();
        xhr.abort();
    }
    // Third arg = HTTP status (undefined on timeout/abort), also on success and on unparsable bodies.
    function finish(err, body) {
        if (done) return;
        cancel();
        if (cb) cb(err, body, xhr.readyState === XMLHttpRequest.DONE ? xhr.status : undefined);
    }
    xhr.onreadystatechange = function () {
        if (xhr.readyState !== XMLHttpRequest.DONE || done) return;
        if (xhr.status < 200 || xhr.status >= 300) return finish(httpError(xhr.status));
        var body = null;
        try {
            body = raw ? xhr.responseText : xhr.responseText ? JSON.parse(xhr.responseText) : null;
        } catch (e) {
            return finish("Réponse invalide du serveur.");
        }
        finish(null, body);
    };
    try {
        xhr.open(method, url);
        var h = clientParams(platform);
        h.Accept = raw ? "*/*" : "application/json";
        if (token) h["X-Plex-Token"] = token;
        for (var k in h) xhr.setRequestHeader(k, h[k]);
        pending.push(abort);
        if (cfg.setTimeout)
            timer = cfg.setTimeout(function () {
                timer = null;
                if (done) return;
                finish("Le serveur ne répond pas (délai dépassé).");
                xhr.abort();
            }, timeoutMs);
        xhr.send();
    } catch (e) {
        finish("Requête impossible : " + e);
    }
}

function pms(method, path, params, cb, timeoutMs) {
    if (!server || !server.uri) return cb && cb("Aucun serveur Plex sélectionné.");
    var q = qs(params || {});
    request(method, server.uri + path + (q ? "?" + q : ""), server.token, timeoutMs || BROWSE_MS, cb);
}

function tv(method, path, cb) {
    request(method, (cfg.plexTv || "https://plex.tv") + path, userToken, BROWSE_MS, cb);
}

// Wraps cb: extracts MediaContainer and maps it with pick(); bad JSON shapes become an error, never a throw.
function mc(cb, pick) {
    return function (err, body) {
        if (err) return cb(err);
        var res;
        try {
            res = pick((body && body.MediaContainer) || {});
        } catch (e) {
            return cb("Réponse invalide du serveur.");
        }
        if (res === undefined) return cb(httpError(404));
        cb(null, res);
    };
}

function metadataList(c) { return c.Metadata || []; }

function save() {
    if (cfg.save) cfg.save(state());
}

// --- state

function init(c) {
    cfg = c || {};
    clientId = cfg.clientId || "";
    userToken = cfg.userToken || "";
    server = cfg.server || null;
    profile = cfg.profile || "";
    trackPrefs = cfg.trackPrefs || {};
    qualityPrefs = cfg.qualityPrefs || {};
    downloads = cfg.downloads || {};
    conversions = cfg.conversions || {};
    downloading = cfg.downloading || {};
    if (!clientId) {
        clientId = uuid();
        save();
    }
}

function state() {
    return { clientId: clientId, userToken: userToken, server: server, profile: profile, trackPrefs: trackPrefs,
             qualityPrefs: qualityPrefs, downloads: downloads, conversions: conversions,
             downloading: downloading };
}

function logout() {
    abortAll();   // a connect() still running must not save the old account's server after this
    userToken = "";
    server = null;
    profile = "";
    selections = {};
    trackPrefs = {};
    qualityPrefs = {};
    save();
}

// Plex cannot be reached (offline, timeout, 5xx): the pages then offer the household's Freebox copies.
function unreachable(err) { return /injoignable|ne répond pas|joindre le serveur|code 5\d\d/.test(String(err || "")); }

function abortAll() {
    var list = pending.slice();
    for (var i = 0; i < list.length; ++i) list[i]();
}

// --- auth (plex.tv)

function createPin(cb) {
    tv("POST", "/api/v2/pins", function (err, body) {
        if (!err && !(body && body.id && body.code)) err = "Réponse invalide de plex.tv.";
        cb(err, err ? null : body);
    });
}

function checkPin(id, cb) {
    tv("GET", "/api/v2/pins/" + id, function (err, body) {
        if (err) return cb(err === httpError(404) ? "Ce code a expiré, un nouveau code est nécessaire." : err);
        var token = (body && body.authToken) || null;
        if (token) {
            userToken = token;
            save();
        }
        cb(null, token);
    });
}

function listServers(cb) {
    tv("GET", "/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1", function (err, body) {
        if (err) return cb(err);
        cb(null, (Array.isArray(body) ? body : []).filter(function (r) {
            return r && String(r.provides || "").split(",").indexOf("server") >= 0;
        }).map(function (r) {
            r.machineIdentifier = r.clientIdentifier;
            return r;
        }));
    });
}

// No Plex Home → cb(null, []); error → cb(err, []) so the profile gate never mistakes plex.tv down for "no Home".
function homeUsers(cb) {
    tv("GET", "/api/v2/home/users", function (err, body) {
        cb(err || null, err ? [] : ((body && body.users) || []).map(function (u) {
            return { uuid: u.uuid, title: u.title || u.username || "", thumb: u.thumb || "",
                     protected: !!u.protected, admin: !!u.admin };
        }));
    });
}

function switchUser(uuid, pin, cb) {
    tv("POST", "/api/v2/home/users/" + encodeURIComponent(uuid) + "/switch" + (pin ? "?pin=" + encodeURIComponent(pin) : ""),
        function (err, body, status) {
            if (status === 401 || status === 403 || status === 422) return cb("PIN");
            if (!err && !(body && body.authToken)) err = "Réponse invalide de plex.tv.";
            if (err) return cb(err);
            abortAll();   // a connect() still running for the previous profile must not save its server token after this
            userToken = body.authToken;
            server = null;
            profile = body.title || body.username || String(uuid);   // never "": ProfilePage relies on it
            selections = {};
            save();
            cb(null);
        });
}

// Order per docs/plex-api.md §3: local http twin, local https, remote https, relay; all probed in parallel,
// the best-ranked success wins.
function connect(srv, cb) {
    if (!srv) return cb("Serveur inconnu.");
    var mid = srv.machineIdentifier || srv.clientIdentifier;
    var tiers = [[], [], [], []], seen = {};
    (srv.connections || [{ uri: srv.uri, local: true }]).forEach(function (c) {
        if (!c || !c.uri || c.IPv6 || (!c.local && c.uri.indexOf("https:") !== 0)) return;
        if (c.local && !c.relay && !srv.httpsRequired && c.address && c.port)
            tiers[0].push({ uri: "http://" + c.address + ":" + c.port, relay: false });
        tiers[c.relay ? 3 : c.local ? 1 : 2].push(c);
    });
    var cands = tiers[0].concat(tiers[1], tiers[2], tiers[3]).filter(function (c) {
        return !seen[c.uri] && (seen[c.uri] = true);
    });
    var results = [], decided = false;
    function decide() {
        for (var i = 0; i < cands.length; ++i) {
            if (results[i] === undefined) return;   // a better-ranked probe is still running
            if (results[i]) {
                decided = true;
                server = { uri: cands[i].uri, token: srv.accessToken || srv.token, name: srv.name,
                           machineIdentifier: mid, relay: !!cands[i].relay };
                selections = {};
                save();
                return cb(null, server);
            }
        }
        decided = true;
        cb("Impossible de joindre le serveur « " + (srv.name || "") + " ».");
    }
    if (!cands.length) return decide();
    cands.forEach(function (c, i) {
        request("GET", c.uri + "/identity", "", PROBE_MS, function (err, body) {
            if (decided) return;
            results[i] = !err && !!body && !!body.MediaContainer && body.MediaContainer.machineIdentifier === mid;
            decide();
        });
    });
}

// --- browse

// Favorite libraries (the heart in the Plex apps), synced on the account of the current profile:
// section keys of the current server, in the user's order. Any error or no favorite → [] (Home shows every library).
function favoriteLibraries(cb) {
    var base = !cfg.plexTv || cfg.plexTv === "https://plex.tv" ? "https://clients.plex.tv" : cfg.plexTv;
    request("GET", base + "/api/v2/user/settings?key=favoriteLibraries&sharedSettings=1", userToken, BROWSE_MS, function (err, body) {
        var list = [];
        try {
            var d = body;
            if (Array.isArray(d)) d = d.filter(function (s) { return s && s.id === "favoriteLibraries"; })[0] || {};
            if (d && typeof d.value === "string") d = JSON.parse(d.value);
            list = ((d && d.libraries) || []).filter(function (l) {
                return l && server && l.serverId === server.machineIdentifier;
            }).map(function (l) {
                var m = String(l.key || "").match(/(\d+)\/?$/);
                return m ? m[1] : "";
            }).filter(Boolean);
        } catch (e) {
            list = [];
        }
        console.log("Favorite libraries:", err || list.length);   // unverified API: keep visible in the box logs
        cb(null, err ? [] : list);
    });
}

function sections(cb) {
    pms("GET", "/library/sections", null, mc(cb, function (c) {
        return (c.Directory || []).filter(function (d) { return d.type === "movie" || d.type === "show"; });
    }));
}

// opts (optional): {type: "movie"|"show", sort: "addedAt:desc", filters: {unwatched, inProgress, genre, decade}}
// Param names per docs/plex-library-filters.md: shows use their own unwatched/in-progress fields, no decade.
function sectionItems(key, start, size, cb, opts) {
    opts = opts || {};
    var show = opts.type === "show", f = opts.filters || {};
    var params = { type: opts.type ? (show ? 2 : 1) : undefined, sort: opts.sort || "titleSort",
        "X-Plex-Container-Start": start, "X-Plex-Container-Size": size };
    if (f.unwatched) params[show ? "unwatchedLeaves" : "unwatched"] = 1;
    if (f.inProgress) params[show ? "episode.inProgress" : "inProgress"] = 1;
    if (f.genre) params.genre = f.genre;
    if (f.decade && !show) params.decade = f.decade;
    pms("GET", "/library/sections/" + key + "/all", params,
        mc(cb, function (c) {
            return { items: c.Metadata || [], totalSize: parseInt(c.totalSize || c.size || 0, 10) || 0 };
        }));
}

// field "genre" | "decade" → [{key, title}] for the filter menus (decade: movies only)
function filterValues(sectionKey, field, type, cb) {
    pms("GET", "/library/sections/" + sectionKey + "/" + field, { type: type === "show" ? 2 : 1 }, mc(cb, function (c) {
        return (c.Directory || []).map(function (d) { return { key: String(d.key), title: String(d.title || d.key) }; });
    }));
}

function continueWatching(cb) {
    pms("GET", "/hubs/continueWatching", { count: 20 }, mc(cb, function (c) {
        var hub = (c.Hub || [])[0];
        return (hub && hub.Metadata) || c.Metadata || [];
    }));
}

function recentlyAdded(sectionKey, cb) {
    pms("GET", "/library/sections/" + sectionKey + "/all",
        { sort: "addedAt:desc", "X-Plex-Container-Start": 0, "X-Plex-Container-Size": 30 }, mc(cb, metadataList));
}

function metadata(ratingKey, cb) {
    pms("GET", "/library/metadata/" + ratingKey, null, mc(cb, function (c) { return (c.Metadata || [])[0]; }));
}

function children(ratingKey, cb) {
    pms("GET", "/library/metadata/" + ratingKey + "/children", { excludeAllLeaves: 1 }, mc(cb, metadataList));
}

// Item menu actions (v1.3): cb(err, true); bodies are ignored, PMS may answer 200 with no JSON.
function action(method, path, params, cb) {
    pms(method, path, params, function (err, body, status) {
        if (status >= 200 && status < 300) err = null;
        if (cb) cb(err || null, !err);
    });
}

function markWatched(ratingKey, cb) {
    action("GET", "/:/scrobble", { key: ratingKey, identifier: "com.plexapp.plugins.library" }, cb);
}

function markUnwatched(ratingKey, cb) {
    action("GET", "/:/unscrobble", { key: ratingKey, identifier: "com.plexapp.plugins.library" }, cb);
}

function removeFromContinue(ratingKey, cb) {
    action("PUT", "/actions/removeFromContinueWatching", { ratingKey: ratingKey }, cb);
}

function refreshMetadata(ratingKey, cb) {
    action("PUT", "/library/metadata/" + ratingKey + "/refresh", null, cb);
}

// Raw Metadata (movie, show, season, episode), ordered movies, shows/seasons, episodes.
function search(query, cb) {
    query = String(query || "").trim();
    if (!query) return cb(null, []);
    var RANK = { movie: 0, show: 1, season: 1, episode: 2 };
    pms("GET", "/hubs/search", { query: query, limit: 30, includeCollections: 0 }, mc(cb, function (c) {
        var buckets = [[], [], []];
        (c.Hub || []).forEach(function (h) {
            ((h && h.Metadata) || []).forEach(function (m) {
                if (m && RANK[m.type] !== undefined) buckets[RANK[m.type]].push(m);
            });
        });
        return buckets[0].concat(buckets[1], buckets[2]);
    }));
}

// Offline copy downloaded before folders carried their [tag] ("Show - S01E02 - Title", see Disk.title()):
// cb(err, episode ratingKey on the current server, or "").
function findEpisode(name, cb) {
    var m = String(name || "").match(/^(.*) - S(\d+)E(\d+) - (.*)$/), clean = function (t) { return String(t || "").replace(/[\/\\:*?"<>|]/g, " ").trim(); };
    if (!m) return cb(null, "");
    var want = m[1].trim();   // "What If...?" was saved as "What If... " (the ? became a space)
    search(want, function (err, list) {
        var show = (list || []).filter(function (x) { return x.type === "show" && clean(x.title) === want; })[0];
        if (err || !show) return cb(err, "");
        children(show.ratingKey, function (e2, seasons) {
            var se = (seasons || []).filter(function (x) { return +x.index === +m[2]; })[0];
            if (e2 || !se) return cb(e2, "");
            children(se.ratingKey, function (e3, eps) {
                // Two shows with one name (remakes): the episode title must match too, else no link rather than a wrong one.
                var ep = (eps || []).filter(function (x) { return +x.index === +m[3] && m[4].indexOf(clean(x.title)) === 0; })[0];
                cb(e3, ep ? String(ep.ratingKey) : "");
            });
        });
    });
}

function imageUrl(path, w, h) {
    if (!path || !server || !server.uri) return "";
    return server.uri + "/photo/:/transcode?" + qs({ width: Math.round(w), height: Math.round(h), minSize: 1,
        upscale: 1, format: "jpg", url: path, "X-Plex-Token": server.token });
}

// --- playback

function firstMedia(item) { return ((item && item.Media) || [])[0] || null; }
function firstPart(item) { var m = firstMedia(item); return (m && (m.Part || [])[0]) || null; }

function streamsOf(part, type) {
    return ((part && part.Stream) || []).filter(function (s) { return s && s.streamType == type; });
}

// The last selectStreams() for this part wins over the (possibly stale) Stream.selected flags.
function selectedStream(part, type) {
    var list = streamsOf(part, type), mem = part && selections[part.id];
    if (mem && mem[type] !== undefined)
        return list.filter(function (s) { return s.id == mem[type]; })[0] || null;
    return list.filter(function (s) { return s.selected; })[0] || (type === 2 ? list[0] || null : null);
}

// What the Freebox Player cannot decode in this media (subtitles aside), [] = it plays it as is; else an offline copy
// is converted by Plex first. Short French sentences, shown in the Téléchargements info box.
// anyNetwork: ignore the relay rule (the offline copy on the Freebox disk does not go through the Plex relay).
function setPlayer(model) { player4k = /^fbx7/.test(String(model || "")); playerSafe = false; }
// A direct play the Player refused (a model or codec not checked here): safe rules until the app restarts, so the
// fallback has Plex convert the file instead of copying the same stream again.
function markDirectBroken() {
    if (!playerSafe) console.log("Plex: direct play failed, H.264 1080p + AAC/AC3 only from now on");
    player4k = false;
    playerSafe = true;
}

function boxIssues(item, anyNetwork) {
    var m = firstMedia(item), p = firstPart(item), out = [], no = "La Freebox ne lit pas ";
    if (!p || !p.key) return ["Fichier introuvable sur le serveur."];
    if (server && server.relay && !anyNetwork) out.push("Le serveur Plex passe par un relais.");
    var cont = String(m.container || p.container).toLowerCase();
    if (DIRECT_CONTAINERS.indexOf(cont) < 0) out.push(no + "le format de fichier " + cont.toUpperCase() + ".");

    var v = streamsOf(p, 1)[0] || {};
    var vcodec = String(v.codec || m.videoCodec).toLowerCase(), h = parseInt(v.height || m.height, 10) || 0;
    if (h > (player4k ? 2160 : 1080)) out.push(no + "l'image en " + (h >= 2000 && h <= 2160 ? "4K" : h + "p") + ".");
    if (vcodec === "h264") {
        if ((parseInt(v.bitDepth, 10) || 8) > 8 || /10/.test(v.profile || "")) out.push(no + "la vidéo en 10 bits.");
        if ((parseInt(v.level, 10) || 0) > (player4k ? 51 : 41)) out.push(no + "la vidéo H.264 niveau " + (v.level / 10).toFixed(1) + ".");
    } else if ((playerSafe ? [] : player4k ? ["hevc", "vp9"] : ["mpeg2video", "vc1", "mpeg4"]).indexOf(vcodec) < 0) {
        out.push(no + "la vidéo " + codecName(vcodec) + ".");
    }
    // Dolby Vision without an HDR10 base layer (profile 5) shows wrong colours on an HDR10 Player: Plex tone-maps it.
    if (player4k && v.DOVIPresent && !(+v.DOVIBLCompatID > 0)) out.push(no + "le Dolby Vision de ce fichier.");

    var a = selectedStream(p, 2);
    var acodec = String(a ? a.codec : m.audioCodec).toLowerCase(), dts = acodec === "dca" || acodec === "dts";
    if ((a || m.audioCodec) && (playerSafe ? ["aac", "ac3"] : DIRECT_AUDIO).indexOf(acodec) < 0
            && !(dts && !playerSafe && !/hd|ma|hra|x/i.test((a && a.profile) || "")))   // DTS core plays
        out.push(no + "le son " + codecName(acodec) + (dts ? "-HD" : "") + ".");
    return out;
}

// Also needs a copy: another language than the file's first one (QtMultimedia 5 cannot pick an audio track). Not listed
// in boxIssues: the owner found every wording of it unreadable; the info box says the copy has that language only.
function boxCanPlay(item, anyNetwork) {
    var p = firstPart(item), a = selectedStream(p, 2);
    return !boxIssues(item, anyNetwork).length && !(a && a !== streamsOf(p, 2)[0]);
}

// clientSubs: the app draws text subtitles itself, so only an image subtitle still forces a transcode (burn).
// converted: the offline copy is the one Plex converted for the box (H.264 + the audio chosen at download time).
function canDirectPlay(item, anyNetwork, clientSubs, converted) {
    return (!!converted || boxCanPlay(item, anyNetwork))
        && (!selectedStream(firstPart(item), 3) || !!(clientSubs && textSubtitle(item)));
}

function profileExtra(protocol) {
    return [
        "add-transcode-target(type=videoProfile&context=streaming&protocol="
            + (protocol === "http" ? "http&container=mkv" : "hls&container=mpegts") + "&videoCodec=h264&audioCodec=aac,ac3)",
        "add-direct-play-profile(type=videoProfile&container=mkv,mp4,mov,mpegts,avi&videoCodec="
            + (playerSafe ? "h264" : player4k ? "h264,hevc,vp9" : "h264,mpeg2video,vc1,mpeg4")
            + "&audioCodec=" + (playerSafe ? "aac,ac3" : "aac,ac3,eac3,mp3") + "&subtitleCodec=*)",
        "add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.level&value=" + (player4k ? 51 : 41) + "&isRequired=true)",
        "add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.bitDepth&value=8&isRequired=true)"
    ].join("+");
}

function playback(item, opts) {
    opts = opts || {};
    var cap = opts.maxVideoBitrate || 0;   // kb/s quality cap chosen in the player, 0 = original
    var direct = !cap && canDirectPlay(item, false, opts.clientSubs), p = firstPart(item);
    var protocol = opts.protocol || (direct ? "direct" : "hls");
    if (protocol === "direct" && !direct) protocol = "hls";
    if (protocol === "hls" && hlsBroken) protocol = "http";
    // session: this transcode (stop/ping); id: the playback session the server lists, kept across restarts (opts.id).
    var res = { url: "", protocol: protocol, session: uuid(), offsetMs: opts.offsetMs || 0 };
    res.id = opts.id || res.session;
    if (!p || !server || !server.uri) return res;

    var relay = !!server.relay, isDirect = protocol === "direct";
    var params = {
        path: "/library/metadata/" + item.ratingKey, mediaIndex: 0, partIndex: 0,
        protocol: protocol === "hls" ? "hls" : "http",
        directPlay: isDirect ? 1 : 0, hasMDE: isDirect ? 1 : undefined, directStream: cap ? 0 : 1, directStreamAudio: 1,
        fastSeek: 1, copyts: 1, videoResolution: relay || (cap && cap < 8000) ? "1280x720" : cap || !player4k ? "1920x1080" : "3840x2160", videoQuality: 100,
        maxVideoBitrate: relay ? Math.min(cap || 2000, 2000) : cap || undefined, location: relay ? "wan" : "lan",
        subtitles: selectedStream(p, 3) && !(opts.clientSubs && textSubtitle(item)) ? "burn" : "none",
        subtitleSize: 100, audioBoost: 100,
        offset: Math.floor(res.offsetMs / 1000), mediaBufferSize: 102400, autoAdjustQuality: 0,
        session: res.session, "X-Plex-Session-Identifier": res.id,
        "X-Plex-Client-Profile-Name": "Generic", "X-Plex-Client-Profile-Extra": profileExtra(protocol),
        "X-Plex-Token": server.token
    };
    var client = clientParams("Generic");
    for (var k in client) params[k] = client[k];
    var q = qs(params);

    // Decision first (reserves bandwidth for direct play); its text is logged because the Generic profile is unverified.
    // res.details = decisionText() for the player OSD, then res.decided() if the player set it meanwhile.
    request("GET", server.uri + "/video/:/transcode/universal/decision?" + q, server.token, BROWSE_MS, function (err, body) {
        var c = (body && body.MediaContainer) || {};
        res.details = decisionText(item, c);
        console.log("Plex decision:", err || (c.generalDecisionCode + " " + c.generalDecisionText), res.details);
        if (res.decided) res.decided();
    }, "Generic");

    if (isDirect) {
        var dq = clientParams();
        dq["X-Plex-Token"] = server.token;
        dq["X-Plex-Session-Identifier"] = res.id;
        res.url = server.uri + p.key + "?" + qs(dq);
    } else {
        res.url = server.uri + "/video/:/transcode/universal/start." + (protocol === "hls" ? "m3u8" : "mkv") + "?" + q;
    }
    return res;
}

var CODEC_NAMES = { h264: "H.264", mpeg2video: "MPEG-2", mpeg4: "MPEG-4", dca: "DTS", truehd: "TrueHD", eac3: "E-AC3" };
function codecName(c) {
    c = String(c || "").toLowerCase();
    return CODEC_NAMES[c] || c.toUpperCase();
}

// What Plex does with the video and audio, from the decision answer c (its streams carry the output codec, height and
// decision copy|transcode, with the source stream ids): "Vidéo HEVC → H.264 1080p · Audio AC3 copié". "" if unknown.
function decisionText(item, c) {
    var part = ((((((c && c.Metadata) || [])[0] || {}).Media || [])[0] || {}).Part || [])[0], out = [];
    [[1, "Vidéo", "copiée"], [2, "Audio", "copié"]].forEach(function (t) {
        var s = streamsOf(part, t[0])[0];
        if (!s || !s.codec) return;
        var src = streamsOf(firstPart(item), t[0]).filter(function (x) { return x.id == s.id; })[0] || {};
        out.push(t[1] + " " + (s.decision !== "transcode" ? codecName(s.codec) + " " + t[2]
            : (src.codec ? codecName(src.codec) + " → " : "") + codecName(s.codec) + (t[0] === 1 && s.height ? " " + s.height + "p" : "")));
    });
    return out.join(" · ");
}

// "Vidéo HEVC 1080p · Audio AC3 Français": the item's first video and first audio (the track a file plays as it is).
function streamsText(item) {
    var p = firstPart(item), v = streamsOf(p, 1)[0], a = streamsOf(p, 2)[0], out = [];
    if (v && v.codec) out.push("Vidéo " + codecName(v.codec) + (v.height ? " " + v.height + "p" : ""));
    if (a && a.codec) out.push("Audio " + codecName(a.codec) + (a.language ? " " + a.language : ""));
    return out.join(" · ");
}

// Absolute ms Plex has converted (Tautulli's formula): maxOffsetAvailable is absolute seconds; progress is a percentage
// of the duration counted from the session's start offset (the fallback: maxOffsetAvailable can be 0 on http sessions).
function convertedMs(ts, offsetMs, durationMs) {
    if (ts.complete == 1) return durationMs;
    return Math.min(durationMs, +ts.maxOffsetAvailable > 0 ? ts.maxOffsetAvailable * 1000
                                : offsetMs + (+ts.progress || 0) * durationMs / 100);
}

// cb(err, ms): convertedMs() of a running transcode. Short timeout: the player polls it every 3 s while the OSD shows.
function transcodeConverted(session, offsetMs, durationMs, cb) {
    pms("GET", "/transcode/sessions/" + encodeURIComponent(session), null, mc(cb, function (c) {
        var ts = (c.TranscodeSession || [])[0];
        return ts ? convertedMs(ts, offsetMs, durationMs) : undefined;
    }), 2500);
}

// Selected subtitle Stream when it is text the app can draw (Subs.js), else null (none, or an image format).
function textSubtitle(item) {
    var s = selectedStream(firstPart(item), 3);
    return s && TEXT_SUBS.indexOf(String(s.codec || "").toLowerCase()) >= 0 ? s : null;
}

// cb(err, cues): cues of Subs.parse() for the selected text subtitle (docs/plex-api.md §6g). Sources are tried in
// order until one gives a cue; each try logs one line (never the text or the token) so the box logs show what works.
var cueCache = {}, cueKeys = [];   // stream -> cues, last 4: an embedded track takes the server a while to extract
function subtitleCues(item, cb) {
    var st = textSubtitle(item), ck = st && server ? server.machineIdentifier + "|" + st.id + "|" + (st.key || "") : "";
    if (ck && cueCache[ck]) return cb(null, cueCache[ck]);
    fetchCues(item, function (err, list) {
        if (!err && list && list.length && ck) {
            cueCache[ck] = list;
            cueKeys.push(ck);
            if (cueKeys.length > 4) delete cueCache[cueKeys.shift()];
        }
        cb(err, list);
    });
}

// Embedded track: the server extracts it as an SRT sidecar, as the Plex for LG app asks on direct play. Query of the
// extraction; a decision with the same query must open the session first (HTTP 400 otherwise, seen on the box).
function embeddedSubQuery(item, session) {
    var params = {
        path: "/library/metadata/" + item.ratingKey, mediaIndex: 0, partIndex: 0, protocol: "http",
        directPlay: 1, directStream: 1, directStreamAudio: 1, hasMDE: 1, fastSeek: 1, copyts: 1,
        subtitles: "sidecar", advancedSubtitles: "text", subtitleSize: 100, location: server.relay ? "wan" : "lan",
        session: session, "X-Plex-Session-Identifier": session, "X-Plex-Client-Profile-Name": "Generic",
        // Video transcode target only (Generic has none), plus the SRT subtitle target.
        "X-Plex-Client-Profile-Extra": profileExtra("http").split("+")[0]
            + "+add-transcode-target(type=subtitleProfile&context=all&protocol=http&container=srt&subtitleCodec=srt)",
        "X-Plex-Token": server.token
    }, client = clientParams("Generic");
    for (var k in client) params[k] = client[k];
    return qs(params);
}

// Text subtitles to keep with an offline copy, so they work without the server: the selected one first, then the other
// sidecar files (small), 8 at most; an embedded track only when selected (the server reads the whole file to extract it).
// cb([{id, label, chosen, url}]); the url carries the token, like the video's download url.
function subtitleFiles(item, cb) {
    var p = firstPart(item), sel = selectedStream(p, 3), out = [], emb = null;
    if (!server || !server.uri || !p) return cb(out);
    streamsOf(p, 3).forEach(function (s) {
        var codec = String(s.codec || "").toLowerCase();
        if (TEXT_SUBS.indexOf(codec) < 0) return;
        var e = { id: s.id, label: s.extendedDisplayTitle || s.displayTitle || s.language || ("Piste " + s.id), chosen: s === sel };
        if (s.key) {
            e.url = server.uri + s.key + "?" + qs({ encoding: "utf-8", format: codec === "smi" || codec === "sami" ? "srt" : undefined,
                                                   "X-Plex-Token": server.token });
            out.push(e);
        } else if (s === sel) {
            emb = e;
        }
    });
    out.sort(function (a, b) { return b.chosen - a.chosen; });
    out = out.slice(0, 8);
    if (!emb) return cb(out);
    var eq = embeddedSubQuery(item, uuid());
    request("GET", server.uri + "/video/:/transcode/universal/decision?" + eq, server.token, BROWSE_MS, function (err) {
        console.log("Subs: offline copy, embedded track", err || "decision OK");
        if (!err) {
            emb.url = server.uri + "/subtitles/:/transcode/universal/start?" + eq;
            out.unshift(emb);
        }
        cb(out);
    }, "Generic");
}

function fetchCues(item, cb) {
    var s = textSubtitle(item), tries = [];
    if (!s || !item.ratingKey || !server || !server.uri) return cb("Aucun sous-titre texte sélectionné.");
    var codec = String(s.codec).toLowerCase(), session = s.key ? "" : uuid();
    if (s.key) {
        // Sidecar file, in UTF-8 like plex-for-kodi asks; the server converts SAMI to SRT.
        var q = qs({ encoding: "utf-8", format: codec === "smi" || codec === "sami" ? "srt" : undefined });
        tries.push(["sidecar", server.uri + s.key + "?" + q, BROWSE_MS], ["sidecar-raw", server.uri + s.key, BROWSE_MS]);
    } else {
        var eq = embeddedSubQuery(item, session);
        tries.push(["embedded", server.uri + "/subtitles/:/transcode/universal/start?" + eq, SUBS_MS],
                   ["embedded-universal", server.uri + "/video/:/transcode/universal/subtitles?" + eq, SUBS_MS]);
    }
    function done(err, cues) {
        if (session) stopTranscode(session);
        cb(err, cues);
    }
    function next(lastErr) {
        var t = tries.shift();
        if (!t) return done(lastErr || "Sous-titres illisibles.");
        request("GET", t[1], server.token, t[2], function (err, body, status) {
            var cues = err || t[0] === "decision" ? [] : Subs.parse(body, codec);
            console.log("Subs:", codec, t[0], "HTTP", status === undefined ? "timeout" : status, "->", cues.length, "cues,",
                        String(body || "").length, "bytes");
            if (cues.length) done(null, cues); else next(t[0] === "decision" ? null : err);
        }, session ? "Generic" : undefined, true);
    }
    // The server only extracts a track for a session it knows (HTTP 400 otherwise, seen on the box): a decision opens it.
    if (session) tries.unshift(["decision", server.uri + "/video/:/transcode/universal/decision?" + eq, BROWSE_MS]);
    next(null);
}

// Offline copies: the tag goes in the folder name, so a copy is only linked back on the server it came from.
function downloadTag(rk) { return server && rk ? String(server.machineIdentifier || "").slice(0, 8) + "-" + rk : ""; }
function downloadPath(rk) { return downloads[downloadTag(rk)] || ""; }
function setDownloads(map) { downloads = map || {}; save(); }
function downloadBusy(rk) { return !!downloading[downloadTag(rk)]; }
function setDownloading(tag, on) {
    if (!tag || !!downloading[tag] === on) return;
    if (on) downloading[tag] = true; else delete downloading[tag];
    save();
}

// Plex download queue (docs/plex-api.md §6h): the server converts a copy the box cannot play into H.264 + the selected
// audio, then serves the file. cb(err, {q, i}).
function convert(item, cb) {
    if (!server || !server.uri || !item || !item.ratingKey) return cb("Aucun serveur Plex sélectionné.");
    var base = server.uri + "/downloadQueue", sess = uuid();
    request("POST", base, server.token, BROWSE_MS, function (err, body) {
        var q = (((body && body.MediaContainer) || {}).DownloadQueue || [])[0];
        console.log("Plex conversion: queue", err || (q && q.id));
        if (err || !q) return cb(err || "Conversion impossible sur ce serveur Plex.");
        var params = {
            keys: "/library/metadata/" + item.ratingKey, path: "/library/metadata/" + item.ratingKey,
            mediaIndex: 0, partIndex: 0, protocol: "http", context: "static", location: "lan",
            directPlay: 0, directStream: 1, directStreamAudio: 1, fastSeek: 1,
            videoResolution: "1920x1080", maxVideoBitrate: 10000, videoQuality: 100, subtitles: "none",
            session: sess, transcodeSessionId: sess, "X-Plex-Client-Profile-Name": "Generic",
            "X-Plex-Client-Profile-Extra": profileExtra("http").replace("context=streaming", "context=static")
        };
        request("POST", base + "/" + q.id + "/add?" + qs(params), server.token, BROWSE_MS, function (e2, b2) {
            var it = (((b2 && b2.MediaContainer) || {}).AddedQueueItems || [])[0];
            console.log("Plex conversion: add", item.ratingKey, e2 || (it && it.id));
            if (e2 || !it) return cb(e2 || "Conversion refusée par le serveur Plex.");
            cb(null, { q: q.id, i: it.id, u: server.uri, p: profile });
        }, "Generic");
    }, "Generic");
}

// The queue item lives on that server for that profile: another one must not poll, fetch or delete it (same ids).
function ownConversion(c) { return !!server && !!server.uri && (!c.u || (c.u === server.uri && c.p === profile)); }

// cb(err, status, progress): status deciding|waiting|processing|available|error|expired, progress 0-100.
function conversion(c, cb) {
    if (!ownConversion(c)) return cb("Conversion lancée depuis un autre serveur ou profil Plex.");
    request("GET", server.uri + "/downloadQueue/" + c.q + "/items/" + c.i, server.token, BROWSE_MS, function (err, body) {
        var it = (((body && body.MediaContainer) || {}).DownloadQueueItem || [])[0] || {};
        var ts = it.TranscodeSession || {};
        console.log("Plex conversion:", c.q + "/" + c.i, err || it.status, ts.progress === undefined ? "" : ts.progress);
        cb(err, it.status || "", Math.floor(ts.progress || 0));
    }, "Generic");
}

// The converted file, fetched by the Freebox Server (same token shortcut as the original download).
function conversionUrl(c) {
    var p = clientParams();
    p["X-Plex-Token"] = server.token;
    return server.uri + "/downloadQueue/" + c.q + "/item/" + c.i + "/media?" + qs(p);
}

// Frees the converted file on the server.
function endConversion(c) {
    if (ownConversion(c)) request("DELETE", server.uri + "/downloadQueue/" + c.q + "/items/" + c.i, server.token, BROWSE_MS, null, "Generic");
}

function setConversions(map) { conversions = map || {}; save(); }

function markHlsBroken() {
    hlsBroken = true;
}

function selectStreams(partId, audioStreamID, subtitleStreamID, cb) {
    pms("PUT", "/library/parts/" + partId,
        { allParts: 1, audioStreamID: audioStreamID, subtitleStreamID: subtitleStreamID }, function (err) {
            if (!err) {
                var mem = selections[partId] || {};
                if (audioStreamID !== undefined && audioStreamID !== null) mem[2] = audioStreamID;
                if (subtitleStreamID !== undefined && subtitleStreamID !== null) mem[3] = subtitleStreamID;
                selections[partId] = mem;
            }
            if (cb) cb(err, !err);
        });
}

// Language choice per show and profile: episode 2 starts with the audio and subtitles picked on episode 1.
// shortcut: one entry per show kept forever (a few bytes each), prune if the saved state ever gets big.
function streamLang(s) { return s.languageCode || s.language || ""; }
function partStreams(item) { return (firstPart(item) || {}).Stream || []; }
function prefKey(item) {
    return item && item.type === "episode" && item.grandparentRatingKey ? profile + "|" + item.grandparentRatingKey : "";
}

function rememberTracks(item) {
    var key = prefKey(item), st = partStreams(item);
    if (!key) return;
    var a = st.filter(function (s) { return s.streamType == 2 && s.selected; })[0];
    var sub = st.filter(function (s) { return s.streamType == 3 && s.selected; })[0];
    trackPrefs[key] = { a: a ? streamLang(a) : "", s: sub ? streamLang(sub) : null, f: !!(sub && sub.forced) };
    save();
}

// Quality cap chosen in the player (kb/s, 0 = original), per profile and title: a show keeps one for all its episodes.
function qualityKey(item) {
    var k = item && (item.grandparentRatingKey || item.ratingKey);
    return k ? profile + "|" + k : "";
}
function savedQuality(item) { return qualityPrefs[qualityKey(item)] || 0; }
function rememberQuality(item, kbps) {
    var k = qualityKey(item);
    if (!k) return;
    if (kbps) qualityPrefs[k] = kbps; else delete qualityPrefs[k];
    save();
}

// cb(err, changed): selects the remembered languages on this episode (server side, like selectStreams)
// and mirrors them on item's streams. No request when the episode already matches.
function applyShowTracks(item, cb) {
    var p = trackPrefs[prefKey(item)], part = firstPart(item), st = partStreams(item);
    if (!p || !part) return cb(null, false);
    var of = function (type) { return streamsOf(part, type); };
    var curA = of(2).filter(function (s) { return s.selected; })[0], curS = of(3).filter(function (s) { return s.selected; })[0];
    var a = p.a && (!curA || streamLang(curA) !== p.a) ? of(2).filter(function (s) { return streamLang(s) === p.a; })[0] : null;
    var want = p.s === null ? null
        : of(3).filter(function (s) { return streamLang(s) === p.s && !!s.forced === p.f; })[0]
          || (!p.f && of(3).filter(function (s) { return streamLang(s) === p.s; })[0]);   // forced only: never full subtitles
    var subChange = p.s === null ? !!curS : !!want && want !== curS && !(curS && streamLang(curS) === p.s && !!curS.forced === p.f);
    if (!a && !subChange) return cb(null, false);
    selectStreams(part.id, a ? a.id : undefined, subChange ? (want ? want.id : 0) : undefined, function (err) {
        if (!err) st.forEach(function (s) {
            if (a && s.streamType == 2) s.selected = s === a;
            if (subChange && s.streamType == 3) s.selected = s === want;
        });
        cb(err, !err);
    });
}

function timeline(item, playState, timeMs, session) {
    if (!item || !item.ratingKey) return;
    var duration = parseInt(item.duration, 10) || 0, t = Math.max(0, Math.round(timeMs || 0));
    pms("POST", "/:/timeline", {
        ratingKey: item.ratingKey, key: "/library/metadata/" + item.ratingKey, state: playState,
        time: duration ? Math.min(t, duration) : t, duration: duration || undefined,
        "X-Plex-Session-Identifier": session
    });
}

function pingTranscode(session) {
    pms("GET", "/video/:/transcode/universal/ping", { session: session });
}

function stopTranscode(session) {
    pms("GET", "/video/:/transcode/universal/stop", { session: session });
}
