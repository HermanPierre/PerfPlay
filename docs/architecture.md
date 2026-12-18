# PerfPlay — architecture contract (v1)

Plex client for Freebox Player (Révolution/Delta). QML on Qt 5 (5.15 on the box since 2022, but stay
at `import QtQuick 2.7` / `import QtMultimedia 5.5` max like the official samples). ES5 JavaScript only
(no let/const/arrow functions: the desktop and box engines differ). Read docs/freebox-player.md and
docs/plex-api.md before writing code: they hold the verified facts (video API, remote keys, codecs, Plex endpoints).
Only public modules: QtQuick, QtMultimedia, fbx.application, fbx.ui.*, fbx.async, fbx.web, and fbx.system for
`Device.model` only (main.qml, loaded at run time: absent on desktop). Never fbx.media, fbx.os.*, fbx.wl. No C++.

## Box facts that shape the design (from docs/freebox-player.md)
- Video = QtMultimedia `MediaPlayer` + `VideoOutput`. **No audio/subtitle track selection on the box**:
  track choice is done server-side by Plex (selectStreams + transcode/remux).
- Hardware decode: H.264 8-bit ≤ High@4.1 ≤ 1080p, MPEG-2, VC-1, MPEG-4 ASP; no HEVC/VP9/AV1/Hi10P.
  Audio: AAC, AC3, E-AC3, DTS core, MP3, FLAC, Vorbis (TrueHD/DTS-HD passthrough only → treat as unsupported).
  Containers: mkv, mp4, mov, ts, avi.
- HLS playback through QtMultimedia on the box is **unverified** → the transcode protocol must be switchable
  (HLS first, progressive HTTP fallback) — see Playback rules.
- The Application window is transparent on the box and video may be drawn on a hardware plane behind it:
  pages draw no full-screen background; `main.qml` draws it and hides it while the top page has
  `property bool videoPage: true` (PlayerPage).
- Remote keys: OK=`Qt.Key_Return`, Back=`Qt.Key_Back`, arrows, digits, play/pause=`Qt.Key_MediaTogglePlayPause`,
  yellow=`Qt.Key_Help` (measured on the box, 0x01000058; the SDK sample says `Key_Info`, both accepted), green=`Qt.Key_Menu`, blue=`Qt.Key_Search`. Stop/FF/REW/Next/Prev unverified: also accept
  `Key_MediaStop`, `Key_MediaPlay`, `Key_MediaPause`, `Key_MediaNext`, `Key_MediaPrevious`, `Key_Forward`, and on
  desktop Space=play/pause, Left/Right=seek.
- HTTPS to `*.plex.direct` is unverified on the box → prefer the server's local `http://IP:32400` connection.

Scope v1: movies + TV shows, browse, resume, play, audio/subtitle choice. Out: music, photos,
live TV, search, multi-user/Plex Home switching, downloads.

## Files and owners (one owner per file, never edit a file you do not own)

| File | Owner | Role |
| --- | --- | --- |
| `app/main.qml` | lead | Application root, PageStack, startup routing, arg overrides |
| `app/PageStack.qml` | lead | Minimal page stack that keeps pages alive (instant back) |
| `app/plex/Plex.js` | api | All Plex HTTP: auth, servers, browse, images, playback URLs, timeline |
| `app/plex/Subs.js` | api | Text subtitle parser (SRT, WebVTT, ASS/SSA) + cue lookup; self-test `node tools/test_subs.js` |
| `app/plex/Store.qml` | api | Persistence of clientId, userToken, server (see "Persistence") |
| `app/pages/LoginPage.qml` | login | PIN login + server choice |
| `app/pages/HomePage.qml` | browse | Rows: Continue watching, Recently added, one row per library |
| `app/pages/LibraryPage.qml` | browse | Poster grid of one section, paged loading |
| `app/components/Poster.qml` | browse | Poster tile (Image + title), used by Home and Library |
| `app/pages/ShowPage.qml` | detail | Show → seasons → episodes |
| `app/pages/DetailPage.qml` | detail | Movie/episode detail: Play / Resume / From start, audio + subtitle picker |
| `app/pages/PlayerPage.qml` | player | Fullscreen video, OSD, seek, timeline reporting, fallback |
| `tools/fakeplex.py` | test | Fake plex.tv + Plex Media Server for local tests |
| `tests/tst_*.qml` | per owner | qmltestrunner tests |

## Navigation (PageStack.qml, lead)

- `stack.push(url, props)` creates the page (url relative to `app/`, e.g. `"pages/DetailPage.qml"`),
  sets `props` plus `stack`, hides the page below (kept alive, `visible: false`), gives focus to the new page.
- `stack.pop()` destroys the top page and refocuses the one below (state and scroll intact, no refetch).
- `stack.clear(url, props)` (reset to a single page, e.g. after logout).
- Back key (`Qt.Key_Back`, desktop `Qt.Key_Escape`/`Backspace`): pops. A page that must intercept Back
  (e.g. close a popup) accepts the key in its own `Keys.onPressed`. At depth 1 the key is not accepted.
- `push` is asynchronous (components may load over HTTP on the Player): do not use its return value.
- Page contract: root is `FocusScope { property var stack; anchors.fill: parent; ... }`.
  Optional `function activated()` called each time the page becomes top again after a pop
  (e.g. Home refreshes "Continue watching" after playback).

## Plex.js API (api) — `.pragma library`, callbacks `cb(err, result)`, err = string or null

```
init(cfg)                     // {clientId, userToken, server:{uri, token, name, machineIdentifier}, plexTv,
                              //  setTimeout(fn, ms) → handle, clearTimeout(handle), save(state)}
                              // generates clientId if empty; calls cfg.save(state()) whenever
                              // clientId, userToken or server change (init, checkPin success, connect, logout)
state()                       // returns current {clientId, userToken, server}
logout()                      // clears userToken + server, saves
// auth (plex.tv)
createPin(cb)                 // → {id, code}
checkPin(id, cb)              // → authToken string or null if not yet linked
listServers(cb)               // → [{name, machineIdentifier, accessToken, owned, connections:[{uri, local, relay}]}]
connect(server, cb)           // probes connections (local first), → {uri, token, name, machineIdentifier}
// browse (server)
sections(cb)                  // → [{key, title, type}] only type movie|show
sectionItems(key, start, size, cb)   // → {items:[Metadata], totalSize}
continueWatching(cb)          // → [Metadata]
recentlyAdded(sectionKey, cb) // → [Metadata] (max 30)
metadata(ratingKey, cb)       // → Metadata with Media/Part/Stream
children(ratingKey, cb)       // → [Metadata] seasons or episodes
imageUrl(path, w, h)          // → string, server-resized image URL ("" if no path)
// playback
selectStreams(partId, audioStreamID, subtitleStreamID, cb)   // subtitleStreamID 0 = none
canDirectPlay(item, anyNetwork, clientSubs)   // → bool, see Playback rules
playback(item, opts)          // see Playback rules → {url, protocol, session, id, offsetMs, details}
textSubtitle(item)            // → selected subtitle Stream if it is text (srt, ass, ssa, vtt, mov_text, smi...), else null
subtitleCues(item, cb)        // → Subs.parse() cues [{s, e, t, top}] of that subtitle (docs/plex-api.md §6g)
// Subs.js: parse(text, codecHint) → cues sorted, never overlapping; at(cues, ms, hint) → {t, top, i} (pass i back)
markHlsBroken()               // called by PlayerPage when hls failed; later transcodes default to http
timeline(item, state, timeMs, session)   // fire-and-forget; state playing|paused|stopped|buffering
pingTranscode(session)        // fire-and-forget
stopTranscode(session)        // fire-and-forget
abortAll()                    // cancel in-flight requests (logout)
```
Metadata objects are the raw Plex JSON objects (fields as in docs/plex-api.md). Every request
has a timeout (10 s browse, 4 s probe, 120 s embedded subtitle extraction, 20 s online subtitle search)
and never throws into callers: errors go to `cb(err)`.

## Persistence (api, Store.qml)
Keeps `clientId` (generated once, stable), `userToken`, `server`, `profile`, `trackPrefs` (per-show track languages),
`downloads` (offline copy folders), `conversions` (copies Plex is converting), i.e. `Plex.state()`. Exposes `load()` → the saved object as is
(`{}` if nothing saved: `Plex.init` applies the defaults) and `save(obj)`. `main.qml` (already written) wires it into `Plex.init`;
pages never touch Store. Persistence on the box is undocumented: create the backend dynamically with
`Qt.createQmlObject` inside try/catch, in this order: `Qt.labs.settings 1.0` Settings, then
`fbx.application 1.0` Settings (see sdk/libfbxqml/fbx/application/settings.*), then in-memory. Store the
state as one JSON string. Implementation per docs/freebox-player.md (Freebox Settings, Qt.labs.settings or
LocalStorage — whichever works on the Player; desktop fallback allowed).

## Performance rules (everyone)
- Images: always `Plex.imageUrl(path, w, h)` at the displayed size, `sourceSize` set to the same size,
  `asynchronous: true`, `cache: true`, `fillMode: Image.PreserveAspectCrop`. No QtGraphicalEffects,
  no `layer.enabled`, no shaders, no DropShadow.
- Lists: `ListView`/`GridView` only (never `Repeater` over data), light delegates (one Image, one or two
  Text), `cacheBuffer` ≤ 2 rows/screens, `highlightMoveDuration` ≤ 150, `boundsBehavior: Flickable.StopAtBounds`.
- Paged loading: 50 items per request, next page when the current index is within 2 rows of the loaded end.
- Models: `ListModel.append` with only the fields the delegate needs (no big nested objects in models);
  keep the raw Metadata in a JS array if needed for detail navigation.
- No bindings to functions doing work per frame; no timers faster than 250 ms except during seek.

## Robustness rules (everyone)
- Every callback checks the page is still alive (`if (!page) return;` pattern with a `property bool alive`
  set false in `Component.onDestruction`).
- Every network failure shows a readable French message with "OK = réessayer" — never a blank screen.
- Never index into Plex JSON without guards (`(x.Media || [])[0]`), fields may be missing.
- All user-facing text in French.

## Playback rules (player + api)
- `Plex.canDirectPlay(item)` (exported, pure, unit-tested): true only if container ∈ mkv/mp4/mov/ts/avi;
  video = H.264 8-bit (bitDepth ≤ 8, not "high 10"), level ≤ 41, height ≤ 1080, or mpeg2video/vc1/mpeg4;
  the selected audio stream is aac/ac3/eac3/mp3/flac/vorbis/dts-core AND is the first audio stream of the part;
  no subtitle stream selected (with `clientSubs`, a text subtitle is allowed); not a relay connection.
- `playback(item, opts)` opts `{offsetMs, protocol}`; protocol `"direct"` (only if canDirectPlay), `"hls"`
  (start.m3u8) or `"http"` (progressive `start.mkv?protocol=http`), default = direct if possible else hls.
  Returns `{url, protocol, session, id, offsetMs, details}`: `session` = this transcode (stop, ping,
  `transcodeConverted` for the grey part of the timeline), `id` = `opts.id` kept across quality changes and seeks so the
  server lists one stream, `details` = `decisionText()` once the decision answers (then `res.decided()` if set). Transcodes: `directStream=1`, Generic profile + Profile-Extra
  (docs/plex-api.md §6a), new `session` id each call, `subtitles=burn` when a subtitle is selected and not drawn by the app (selection is
  stored server-side by `selectStreams` beforehand), relay → `maxVideoBitrate=2000&location=wan`.
  URLs carry `X-Plex-Token` and the client `X-Plex-*` params as query params (MediaPlayer sends no headers).
- Subtitles: **text** subtitles (SRT, ASS/SSA, WebVTT, mov_text, SAMI; sidecar or embedded) are drawn by the app:
  `playback(item, {clientSubs: true})` keeps direct play (and the offline copy) and asks the server for
  `subtitles=none`, then `subtitleCues()` + `Subs.at()` feed the overlay. **Image** subtitles (PGS, VobSub, DVB)
  are still burned in by the server (transcode).
- Fallback chain on MediaPlayer error or no position progress for 10 s while not paused:
  direct → http → hls (v1.2: HLS fails on the box) → error screen ("OK = réessayer" restarts the chain).
  Each step at most once per chain.
  `Plex.js` remembers in memory if hls failed this run and then starts transcodes with http directly.
- Seek: direct → `MediaPlayer.seek`. Transcode → restart a new session at the new absolute offset
  (stopTranscode old), debounced 700 ms while keys are held.
- Absolute time: for transcodes the position may restart at 0 after an offset: if, once playing, the position
  is < offsetMs − 5000, add offsetMs. Timeline always sends absolute ms.
- Timeline on every state change + every 10 s while playing; `/video/:/transcode/universal/ping` every 30 s while
  paused on a transcode; on exit: timeline `stopped` + `stopTranscode`. The server marks watched at 90 %.
- Resume: start at `viewOffset` when the user picks "Reprendre".

## Testing
- `tools/fakeplex.py --port 32400` serves both plex.tv endpoints (`/api/v2/pins`, `/api/v2/resources`)
  and server endpoints, JSON fixtures, a generated test video (ffmpeg) for direct play and HLS.
  PIN is linked automatically 3 s after creation.
- App points to it with: `python3 tools/fbx.py local app -- --plex-tv=http://127.0.0.1:32400`.
- Unit tests: `/opt/homebrew/opt/qt@5/bin/qmltestrunner -import sdk/libfbxqml -import sdk/desktop -input tests/`
  with fakeplex running.

## v1.1 additions (wave 2): Plex Home profiles + library sort/filters

Scope add: Plex Home profile choice (with profile PIN), library sort and filters like Plex Web.
Facts: docs/plex-library-filters.md (sort/filter params), Plex Home API below.

### Owners (wave 2)
| File | Owner |
| --- | --- |
| `app/plex/Plex.js`, `tests/tst_plex.qml` | api |
| `app/pages/LibraryPage.qml` | library |
| `tools/fakeplex.py` | fakeplex |
| `app/pages/LoginPage.qml`, `app/pages/HomePage.qml`, `app/pages/ProfilePage.qml` | profiles |
| `app/components/Poster.qml`, `app/pages/ShowPage.qml`, `app/pages/DetailPage.qml`, `app/pages/PlayerPage.qml` | perf |

The app is now named **PerfPlay** (was PerfPlay): every owner renames it in its own files (X-Plex-Product "PerfPlay", UI texts, fixtures). `app/plex/Store.qml` belongs to api.

### Plex.js additions (api)
```
homeUsers(cb)                 // GET {plexTv}/api/v2/home/users → body.users[] → [{uuid, title, thumb, protected, admin}]
                              // (title || username); no Plex Home → cb(null, []); error → cb(err, []) (ProfilePage then refuses to guess)
switchUser(uuid, pin, cb)     // POST {plexTv}/api/v2/home/users/{uuid}/switch (+ ?pin= when pin non-empty)
                              // success: userToken = body.authToken, server = null, profile = body.title, save(), cb(null)
                              // HTTP 401/403/422 → cb("PIN"); anything else → cb(French message)
state()                       // now also returns profile (title of the current Plex Home profile, "" if none)
sectionItems(key, start, size, cb, opts)
                              // opts optional, existing callers unchanged: {type: "movie"|"show",
                              //   sort: "titleSort:asc" | "addedAt:desc" | ... (exact strings: docs/plex-library-filters.md),
                              //   filters: {unwatched: bool, inProgress: bool, genre: id, decade: number}}
                              // unwatched uses the show-specific param for type "show" per the filters doc
filterValues(sectionKey, field, cb)   // field "genre" | "decade" → [{key, title}] for the filter menus
```
`request()` passes the HTTP status as a third callback argument on errors (needed for the PIN check).

### Profile flow (profiles)
- LoginPage: when checkPin yields a token → `Plex.homeUsers` → more than one profile → `stack.clear("pages/ProfilePage.qml")`,
  otherwise the server choice as today. A `homeUsers` error other than 400/404 shows the error screen (OK = réessayer):
  it never reads as "no profiles", which would later open the owner without a PIN when plex.tv is down.
  Token already present when LoginPage opens → server choice (no profile prompt).
- ProfilePage (written by the lead; profiles owner may fix it): after a switch → `stack.clear("pages/LoginPage.qml")`
  → token present → server choice/connect → Home.
- HomePage: green-key menu gets "Changer de profil" above "Se déconnecter" → `stack.clear("pages/ProfilePage.qml")`.
  Header shows "SERVER · PROFILE" when `Plex.state().profile` is set.

### Library sort/filter UI (library)
- A bar above the grid with two buttons: "Trier : <label> ↑/↓" and "Filtrer : <label>". Up from the grid's first row
  focuses the bar, Down returns to the grid. OK opens a popup list; Back closes the popup only (accept the key).
- Sorts: Titre, Date d'ajout, Année, Note, Durée, Date de sortie. Choosing the current sort again flips the direction.
  Default: Titre A→Z.
- Filters: Tous, Non vus, En cours, Genre ▸ (sub-list from `filterValues(key, "genre")`), Décennie ▸
  (`filterValues(key, "decade")`). One filter at a time (shortcut, keeps the UI simple).
- Any change resets the grid and reloads from item 0; answers from an older sort/filter are dropped (generation counter);
  header count = totalSize of the filtered result; empty result shows "Aucun élément ne correspond à ce filtre".
- Choice kept while the page lives (pages stay alive in PageStack); not persisted across restarts.

### Fake server (fakeplex)
- `/api/v2/home/users`: 3 profiles: "Principal" (admin), "Ado" (protected, PIN 1234), "Enfants" (restricted). `switch`
  returns a distinct authToken per profile (wrong/missing PIN on a protected profile → 403); every endpoint accepts those tokens,
  except that Enfants' tokens only reach section 1 (401 elsewhere, like a real PMS).
- `/library/sections/{k}/all` honours `sort` (all fields above, asc/desc) and the filters above, with paging + totalSize.
- `/library/sections/{k}/genre` and `/decade` (and `/filters`, `/sorts` if the filters doc recommends them).
- Fixtures: every movie/show gets genres (ids), year, originallyAvailableAt, addedAt, rating, duration; some watched,
  some in progress, so each filter returns a non-empty, smaller set.

## Performance first (absolute rule, overrides anything above)
The user's top priority is fluidity on the 2010 Atom box. Zero animation anywhere:
- No `Behavior`, `Transition`, `*Animation`, `SmoothedAnimation`, `SpringAnimation`, no fade-in, no scale on focus.
  Focus = border/colour change only. ListView/GridView: `highlightMoveDuration: 0`, `highlightResizeDuration: 0`,
  `highlightFollowsCurrentItem: true`, scroll jumps instantly.
- Images: `asynchronous: true`, `cache: true`, `sourceSize` = displayed size, `smooth: false`, `mipmap: false`;
  never decode larger than displayed. No `clip: true` unless a list really overflows its area.
- Opaque colours (no translucent overlays stacked on posters), no `opacity` < 1 on large items except the Detail backdrop dim.
- Delegates: one Image + at most two Text, no nested Loaders/Repeaters, no bindings calling functions.
- Network: never block the UI; show cached content first, then refresh.

## v1.2 additions (wave 2): audio/subtitle switch during playback + facts measured on the real box

Facts from the first run on the Freebox Player (2026-12-17, firmware with Qt 5.15):
- The app window is **1227×685**, not 1280×720 (overscan safe area). Every layout uses `parent.width/height`
  or anchors, never a hard-coded 1280/720. Check that nothing is cut on the right or bottom at 1227×685.
- HLS (`start.m3u8`) fails within ~150 ms on the box, then the http fallback plays fine. PlayerPage logs
  `MediaPlayer.errorString` + `error` on every failure (we need the reason), and since Plex.js remembers the hls
  failure, later starts go to http directly.
- Login with a real plex.tv account, Home on a real server, Detail, playback and transcode seek all work.

### Owners (wave 2, replaces the perf row above)
| File | Owner |
| --- | --- |
| `app/components/Poster.qml`, `app/pages/ShowPage.qml`, `app/pages/DetailPage.qml` | perf |
| `app/pages/PlayerPage.qml` | player |

### In-player track menu (player)
- Green (`Key_Menu`), yellow (`Key_Info`) or keyboard `T` opens a "Pistes" panel on the right (opaque `#1A1A20`,
  no animation), playback keeps running behind it. Two lists: "Audio" (every streamType 2 of the current part)
  and "Sous-titres" ("Aucun" + every streamType 3). Current choice marked "✓". Left/Right switches list,
  Up/Down moves, OK applies, Back closes the panel only (accept the key).
- Track label: language (`displayTitle` or `languageTag`), codec and channels for audio, "forcé" when `forced`.
- Applying: `Plex.selectStreams(part.id, audioID, subtitleID)` → restart playback at the current absolute
  position through the same restart path as a transcode seek (stopTranscode old session, new `playback()`).
  `canDirectPlay` decides direct vs transcode (a non-first audio track or an image subtitle forces a transcode,
  image subtitles burned in; text subtitles are drawn by the app). Show the text "Changement de piste…" until playing again. Failure → error text,
  previous choice restored server-side.
- The panel never stays open on its own: OK applies and closes it.

### Libraries first (profiles owns HomePage, library owns LibraryPage)
The user could not find the libraries: the "Bibliothèques" row ends up at the bottom of Home.
- HomePage: the "Bibliothèques" row is the **first** row (above "Reprendre"), and gets the initial focus. One tile
  per movie or show library (other types hidden), tile = library title big + "Films" / "Séries". OK opens LibraryPage.
- LibraryPage: the full content of the library in a grid (movies → DetailPage, shows → ShowPage), header
  "TITLE — N éléments", with the sort/filter bar of v1.1. Paging, instant scroll, no animation.

### Done by the lead (commit 0e921c8), player owner: keep it, do not rewrite
- PlayerPage: in-player menu Audio / Sous-titres / Qualité (green, yellow or T), quality cap through
  `Plex.playback(item, {maxVideoBitrate})` (kb/s, forces a transcode, < 8000 → 720p).
- Transcodes start with **http** (HLS fails on the box); fallback order is now direct → http → hls.
- MediaPlayer errors are debounced 400 ms: one failure posts several errors, the late ones used to kill the
  next mode and show "Impossible de lire cette vidéo" although the video could play.
- Holding Left/Right accelerates the seek (10 s, then 30×, 90×, 240×, 600×, 1200× real time).
- Player owner in wave 2: perf audit, 1227×685 check, nothing else.

## v1.3 (wave 2): item menu on the green key, like Plex Web

Green (`Key_Menu`, keyboard `M`) on a focused movie, episode, show or season (Home rows, Library grid,
ShowPage seasons/episodes, DetailPage) opens a menu of actions. On a library tile or with nothing focused,
Home keeps its own menu.

### Owners
| File | Owner |
| --- | --- |
| `app/components/ItemMenu.qml` (+ add `ItemMenu 1.0 ItemMenu.qml` to `app/components/qmldir`) | actions |
| Wiring in HomePage / LibraryPage / ShowPage + DetailPage | profiles / library / perf |

### Plex.js additions (api)
```
markWatched(ratingKey, cb)          // GET /:/scrobble?key=K&identifier=com.plexapp.plugins.library (show/season: all episodes)
markUnwatched(ratingKey, cb)        // GET /:/unscrobble?key=K&identifier=com.plexapp.plugins.library
removeFromContinue(ratingKey, cb)   // PUT /actions/removeFromContinueWatching?ratingKey=K
refreshMetadata(ratingKey, cb)      // PUT /library/metadata/K/refresh
```
fakeplex: the four endpoints; scrobble sets viewCount=1 and viewOffset=0 (show/season: every episode),
unscrobble clears both, removeFromContinue drops the item from the continue hub.

### ItemMenu.qml API (actions) — page owners code against exactly this
```
ItemMenu {
    id: itemMenu
    anchors.fill: parent            // overlay; draws an opaque centered panel, no dimming layer, no animation
    stack: page.stack
    showInfo: true                  // false on DetailPage (no "Infos" entry there)
    onChanged: page.refreshAfter(ratingKey, action)   // signal changed(string ratingKey, string action), after success
}
itemMenu.open(entry, extra)         // entry: {ratingKey, type, title, viewCount, viewOffset, duration,
                                    //   leafCount, viewedLeafCount, grandparentRatingKey, inContinue}
                                    // extra: optional [{label, run}] appended at the end (Home: "Changer de profil",
                                    //   "Se déconnecter"). open() takes focus; Back or green closes it and gives focus
                                    //   back to the item that had it; OK runs the action, then closes.
```
Actions by type (French labels, only those that apply):
- movie / episode: "Reprendre à h:mm:ss" (viewOffset > 0) or "Lire"; "Lire depuis le début" (viewOffset > 0) — both
  fetch `Plex.metadata` then push PlayerPage {item, offsetMs}; "Marquer comme vu" (not watched, or in progress);
  "Marquer comme non vu" (viewCount > 0 or viewOffset > 0); "Retirer de « Reprendre »" (viewOffset > 0 or inContinue);
  "Aller à la série" (episode, grandparentRatingKey → ShowPage); "Infos" (showInfo, → DetailPage);
  "Actualiser les métadonnées".
- show / season: "Ouvrir" (→ ShowPage, for a season the show page); "Marquer comme vu" (viewedLeafCount < leafCount);
  "Marquer comme non vu" (viewedLeafCount > 0); "Actualiser les métadonnées".
- Errors: one line of red text in the panel, menu stays open. Success: `changed(ratingKey, action)` then close.

### Page wiring (page owners)
- Entries must carry the fields above (map them from the Plex JSON where the page builds its model).
- After `changed`: Home reloads "Reprendre" and the row of the item; Library updates that entry in place;
  ShowPage reloads the current season; DetailPage reloads its metadata.
- Watched mark on posters/episode rows (small orange corner when unwatched, like Plex) is allowed if it costs
  one Rectangle per delegate at most.

## v1.4 (wave 2): search

### Owners
| File | Owner |
| --- | --- |
| `app/pages/SearchPage.qml` | search |
| `Plex.search` in Plex.js, `/hubs/search` in fakeplex | api / fakeplex |
| Entry points in HomePage / LibraryPage | profiles / library |

### Plex.js addition (api)
```
search(query, cb)   // GET /hubs/search?query=Q&limit=30&includeCollections=0 → flatten Hub[].Metadata[]
                    // keep types movie, show, season, episode; same entry fields as the item menu (v1.3) + thumb, year,
                    // grandparentTitle, parentIndex, index; order: movies, shows, episodes; empty query → cb(null, [])
```
fakeplex: `/hubs/search` matching titles (case and accent insensitive) across movies, shows, episodes, as Hubs by type.

### SearchPage (search)
- Field at the top: a `TextInput` (the box shows Free's own virtual keyboard through the Qt input method:
  `inputMethodHints: Qt.ImhNoPredictiveText`, call `Qt.inputMethod.show()` when the field gets focus or on OK).
  On the Mac, typing goes straight into the field. Placeholder "Rechercher un film, une série, un épisode…".
- Results as you type: 400 ms debounce, generation counter drops older answers, one request at a time.
  Results in a Poster grid (same Poster component, same perf rules); episodes show "Série · SxxEyy".
  Down from the field → grid, Up from the first grid row → field. OK → DetailPage (movie, episode) or ShowPage
  (show, season). Green → ItemMenu (v1.3). States: "Tapez au moins 2 lettres", "Recherche…", "Aucun résultat".
- The page stays alive in PageStack: Back from a result returns to the same query and results.
- Native text input only (user requirement): a plain QtQuick `TextInput`, so Free's own virtual keyboard AND the
  phone remote apps (Freebox Télécommande, FreeTelec…) that type into the focused field both work. No custom
  on-screen letter grid. The page never intercepts letter/digit keys or `event.text`: only Up/Down/OK/Back are
  handled, and only when the TextInput did not consume them.

### Entry points
- A magnifier button opens SearchPage: the "Rechercher" tile on Home and a third button in the Library bar (after Trier, Filtrer). No remote shortcut: blue (`Key_Search`) is taken by the box for its own search, and yellow is Info.
- Home: a "Rechercher" tile first in the "Bibliothèques" row (OK → SearchPage).

### Done by the lead (commit d211d9b): library sort/filter — library owner: keep it, do not rewrite
- `Plex.sectionItems(key, start, size, cb, opts)` and `Plex.filterValues(sectionKey, field, type, cb)`
  (note the extra `type` argument: "movie" | "show") are implemented; LibraryPage has the Trier / Filtrer bar.
- Library owner in wave 2: only the item menu wiring (v1.3), the blue search key (v1.4) and the perf audit.

## Offline copies (Disk.qml, box only)
- `app/plex/Disk.qml` copies a title to the Freebox Server disk through the Freebox OS API (permissions downloader +
  explorer), one folder per title in `<download dir>/PerfPlay/`; `DownloadsPage` lists, plays and deletes them, and
  Store keeps the folder map (`downloads`). `Shell` does not exist on the Mac: every Disk call answers with an error there.
- A title the box cannot play as is gets converted by Plex first (docs/plex-api.md §6h); Store keeps the pending ones
  (`conversions`), which only advance while a page polls the download state.
- The disk is shared by the household: a profile never opens a copy of an item its own Plex token cannot reach.
