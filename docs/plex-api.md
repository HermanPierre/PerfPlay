# Plex HTTP API reference for PerfPlay (Freebox Player, QML XHR)

The doc was checked in Dec 2026 against the official PMS OpenAPI spec v1.2.5 and the code of clients that work today.
Citations in `[tags]` resolve in the Sources section at the end. **UNVERIFIED** marks a fact no source confirmed.
Box limits (codecs, no track selection in Qt 5 `MediaPlayer`, HLS unknown) come from `docs/freebox-player.md`.

## 1. Headers (every request)
| Header | Value | Note |
|---|---|---|
| `Accept` | `application/json` | PMS answers XML unless JSON is asked for. "New applications should use JSON" [PMS] |
| `X-Plex-Client-Identifier` | UUID generated once and persisted | "Typically required" on PMS calls, and sent on every plex.tv call in the docs [PMS][auth] |
| `X-Plex-Product` / `X-Plex-Version` | `PerfPlay` / app version | Shown in the user's Authorized Devices [auth] |
| `X-Plex-Platform` / `X-Plex-Platform-Version` | `Freebox` / firmware | On transcode calls send `Generic`, as Plezy does [plezy] (§6a) |
| `X-Plex-Device` / `X-Plex-Device-Name` | `Freebox Player` / `Freebox Player (Salon)` | Device-Name is UTF-8 [PMS] |
| `X-Plex-Token` | plex.tv: the user token. PMS: that server's `accessToken` (§3) | [auth] |

- Every `X-Plex-*` header **can also go in the query string** [PMS]. This is required for URLs handed to `MediaPlayer` and to `Image`, since neither can set headers.
- Qt 5.15 QML XHR has **no `timeout` property**: use a `Timer` plus `xhr.abort()`. It does support `PUT`/`DELETE`, and it refuses to set `User-Agent`, `Referer` and `Proxy-*` [qtxhr].
- PMS answers any request with `503` plus `Retry-After` while it starts or migrates its database (body: `{"Response":{"state":"databaseMigration",...}}`) [PMS].

## 2. TV PIN login (legacy token, no crypto needed)
1. `POST https://plex.tv/api/v2/pins` with **no `strong` param**, which gives the short 4-character code for plex.tv/link. `strong=true` gives a long code meant for the OAuth URL, not for typing [auth][myplex `MyPlexPinLogin._getCode`].
   Response: `{"id":564964751,"code":"A1B2","product":"PerfPlay","trusted":false,"qr":"...","clientIdentifier":"...","expiresIn":...,"createdAt":"...","expiresAt":"...","authToken":null,"newRegistration":...}` [lp-spec].
2. Show "Go to **plex.tv/link** and enter `A1B2`". Docs: "For 4-digit pins, you need to use the link page: `https://plex.tv/link/?pin=<code>`" [auth].
3. Poll `GET https://plex.tv/api/v2/pins/{id}` once per second [auth]. Plezy backs off from 1 s to 5 s, and treats `404`/`410` as expired, then creates a new PIN [plezy-auth]. Done when `authToken` is non-null. Stop at `expiresIn` seconds. The short PIN's exact lifetime is **UNVERIFIED** ("much shorter" [auth]), so read `expiresIn`.
4. Check the token on every start with `GET https://plex.tv/api/v2/user`. `200` means valid. `401` means discard it and log in again. Any other status, or no network, does **not** mean the token is invalid [auth].
- Plex now recommends JWT (Ed25519 keypair, 7-day refresh via `clients.plex.tv/api/v2/auth/*`) [auth]. That needs signing in ES5, so skip it. The legacy flow is still what python-plexapi `MyPlexPinLogin` and Plezy use [myplex][plezy-auth]. The legacy flow's deprecation date is **UNVERIFIED**.

## 3. Server discovery and connection choice
`GET https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1` with the user token [auth]. `plex.tv/api/v2/resources` also works: python-plexapi uses it, and Plezy falls back to it [myplex][plezy-auth]. The body is a **top-level JSON array** [plezy-auth].
```json
[{"name":"NAS","provides":"server","clientIdentifier":"0123abcd...","accessToken":"xyz","owned":true,"presence":true,
  "httpsRequired":false,"publicAddressMatches":true,"relay":true,
  "connections":[{"protocol":"https","address":"192.168.1.10","port":32400,"uri":"https://192-168-1-10.<hash>.plex.direct:32400","local":true,"relay":false,"IPv6":false},
                 {"protocol":"https","address":"139.162.158.105","port":8443,"uri":"https://139-162-158-105.<hash>.plex.direct:8443","local":false,"relay":true,"IPv6":false}]}]
```
- Keep a resource when `provides` (comma-separated) contains `server` [myplex `connect`]. `clientIdentifier` equals the server's `machineIdentifier`. Use its **`accessToken`** as `X-Plex-Token` for that PMS [auth][myplex].
- Plex's own ordering: local before remote, relay "only as a last resort as bandwidth on relay connections is limited" [auth]. python-plexapi orders local > remote > relay, then https > http, then IPv4 > IPv6. It also skips local connections of servers you do not own [myplex `preferred_connections`].
- **Recommended order** (weak TLS, see §8):
  1. `local && !relay`: first `http://{address}:{port}`. This is the http twin that plex-for-kodi and Plezy synthesize, LAN only, and only when `httpsRequired` is false [p4k-res][plezy-auth]. Then `uri` (https plex.direct).
  2. `!local && !relay`: `uri` only. Never send the token in cleartext over the WAN.
  3. `relay`: `uri`, then force a transcode capped at 2 Mbps (§8). Skip `IPv6:true`.
- **Probe**: `GET {base}/identity`, which needs no auth (`security: [{}]`) [PMS]. It returns `{"MediaContainer":{"machineIdentifier":"...","version":"1.4x..."}}`. Accept a connection only if `machineIdentifier == clientIdentifier`. Use a 3 s timeout on the LAN and 5 s otherwise (Plezy probes with 5 s [plezy]). Fire the probes in parallel and keep the best-ranked success. A `401` on the first authenticated call means a bad `accessToken`: refetch the resources.

## 4. Browsing (PMS, JSON)
| Need | Call | Response |
|---|---|---|
| Libraries | `GET /library/sections` [library] (spec: `/library/sections/all` [PMS]) | `MediaContainer.Directory[]`: `key` ("1"), `type` (`movie`/`show`), `title`, `thumb`, `art` |
| Section items | `GET /library/sections/{key}/all?type=1` (2 = shows) `&sort=titleSort` [library][PMS] | `MediaContainer.{size,totalSize,offset,Metadata[]}` |
| Paging | Headers or query `X-Plex-Container-Start=0&X-Plex-Container-Size=50` [PMS][base] | Check `totalSize`/`offset`: the server may return a different size. Size 0 returns only `totalSize` |
| Continue watching | `GET /hubs/continueWatching?count=20` [PMS] | `MediaContainer.Hub[]` (keys `/hubs/home/continueWatching`, `/hubs/home/onDeck`, …), each with `Metadata[]`. python-plexapi reads the flat `/hubs/continueWatching/items` [server]. Classic On Deck: `/library/onDeck` [library] |
| Recently added | `GET /library/sections/{key}/all?sort=addedAt:desc&X-Plex-Container-Start=0&X-Plex-Container-Size=20` (python-plexapi `recentlyAdded`) [library]. Global: `/library/recentlyAdded` [library] or hub `/hubs/home/recentlyAdded?type=1` [PMS] | `Metadata[]` |
| Item detail | `GET /library/metadata/{ratingKey}` [PMS] | Full `Media[].Part[].Stream[]`. **List calls may omit `Stream`**, so fetch the detail before playing |
| Show → seasons → episodes | `GET /library/metadata/{showRK}/children?excludeAllLeaves=1`, then `/library/metadata/{seasonRK}/children`. All episodes: `/allLeaves` [video] | `Metadata[]` of type `season` / `episode` |

- A show's `key` in a list **already ends in `/children`** [video, FIX_BUG_50]. Build URLs from `ratingKey`.
- Metadata fields [PMS schema]: `ratingKey` (string, used by timeline and scrobble), `key`, `type`, `title`, `grandparentTitle` (show title on an episode), `parentIndex` (season number), `index` (episode number), `year`, `summary`, `thumb`, `art`, `grandparentThumb`, `duration` (ms), `viewOffset` (ms, only while in progress), `viewCount`, `leafCount`/`viewedLeafCount`.
- `Media[]` (one entry per version): `id`, `container`, `videoCodec`, `audioCodec`, `videoResolution` (`"1080"`, `"720"`, `"sd"`, `"4k"`), `bitrate` (kbps), `width`, `height`, `audioChannels`. `Part[]`: `id`, `key` (`/library/parts/827/1434341184/file.mkv`), `file`, `duration`, `size`, `container` [PMS].
- `Stream[]` [PMS][media]: `id`, `streamType` (1 video, 2 audio, 3 subtitle), `index`, `codec` (`h264`, `hevc`, `mpeg2video`, `aac`, `ac3`, `eac3`, `dca`, `truehd`, `srt`, `ass`, `pgs`, `vobsub`), `languageCode` (3 letters), `displayTitle`, `selected`, `default`, `forced` (subtitles; in python-plexapi, absent from the spec schema), `bitDepth`/`profile`/`level` (video), `channels` (audio), and `key` (only for external sidecar subtitles).
```json
{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1049","key":"/library/metadata/1049","type":"movie","title":"Zoolander","year":2001,
 "thumb":"/library/metadata/1049/thumb/1434341184","duration":5129000,"viewOffset":120000,
 "Media":[{"id":827,"container":"mkv","videoCodec":"mpeg2video","audioCodec":"ac3","bitrate":6564,"Part":[{"id":"827","key":"/library/parts/827/file.mkv","Stream":[...]}]}]}]}}
```
- **Parse defensively**. Official examples mix types (`"id":827` on Media, `"id":"827"` on Part, `"size":"1"`) [PMS], so use `parseInt` and a truthy check. Empty arrays may be omitted (**UNVERIFIED**; just guard with `|| []`).

## 5. Posters resized by the server
`{base}/photo/:/transcode?width=300&height=450&minSize=1&upscale=1&format=jpg&url=<encodeURIComponent(thumb)>&X-Plex-Token=<accessToken>` [server `transcodeImage`][PMS].
- `minSize=1` fills the box (it may overflow one dimension). `upscale=1` enlarges small images. `format` is `jpg|png`, and `quality` defaults to max [PMS].
- `url` is the relative `thumb`. Absolute URLs must point to public http(s) hosts. "If this URL requires a token … it should be given as a query parameter to this url" [PMS]: if a relative thumb returns 401, put `?X-Plex-Token=` inside the URL before encoding it (**UNVERIFIED** that this is ever needed). Request the exact on-screen size.

## 6. Playback
### 6a. Decision, then client profile
`GET /video/:/transcode/universal/decision?<exactly the start params of §6b>` with `Accept: application/json` [PMS]. Plezy and plex-for-kodi build both URLs from the same params [plezy][p4k].
- Response `MediaContainer`: `generalDecisionCode/Text`, `directPlayDecisionCode/Text`, `transcodeDecisionCode/Text`, `mdeDecisionCode`, then `Metadata[0].Media[0].{container,protocol,Part[0].{decision,Stream[].decision}}`, where decision is `directplay|copy|transcode|burn`. Codes: "1xxx playback can succeed, 2xxx general error (such as insufficient bandwidth), 3xxx errors in direct play, 4xxx errors in transcodes" [PMS]. Example: `1001` "Direct play not available; Conversion OK" [PMS]. Plezy treats any code ≥ 2000 as a failure [plezy].
- Spec: `X-Plex-Client-Profile-Name=Generic` "generally should only be used to specify the Generic profile". `X-Plex-Client-Profile-Extra` holds directives joined with `+`, and the whole value is URL-encoded [profile]. **Generic has no transcode targets**: without one the server answers `4005` [plezy]. Encode `(`, `)` and `*` as `%28`, `%29`, `%2A` [plezy].
- PerfPlay profile, built from the codecs in docs/freebox-player.md and the grammar in [profile]. Its exact effect on Generic is **UNVERIFIED**, so log the decision text:
```
add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac,ac3)
+add-direct-play-profile(type=videoProfile&container=mkv,mp4,mov,mpegts,avi&videoCodec=h264,mpeg2video,vc1,mpeg4&audioCodec=aac,ac3,eac3,mp3&subtitleCodec=*)
+add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.level&value=41&isRequired=true)
+add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.bitDepth&value=8&isRequired=true)
```
  - The HLS/mpegts H.264 target is what PKC and Plex's legacy clients request [pkc-var][plezy]. `video.level` comes from the spec example [profile]. The `video.bitDepth` limitation name is **UNVERIFIED**, so keep the client-side check below.
  - plex-for-kodi names the container `matroska` in a direct-play profile [p4k], and whether that differs from `mkv` is **UNVERIFIED**.
  - Progressive fallback if HLS fails on the box: `add-transcode-target(type=videoProfile&context=streaming&protocol=http&container=mkv&videoCodec=h264&audioCodec=aac,ac3)` (spec example [profile]) with `start.mkv?protocol=http&copyts=1` [p4k][PMS].
- **Decide on the client, then confirm with the server.** `hasMDE=1` makes PMS "ignore client profiles when determining if direct play is possible" [PMS]. Plezy saw PMS 1.43 answer "Direct play OK" for HEVC [plezy]. So send `directPlay=1&hasMDE=1` only after this local check passes (PKC sets `hasMDE=directPlay` [pkc-pf]):
  - **Direct play** when: the container and the video codec are in the list above; the video `bitDepth` ≤ 8; H.264 level ≤ 41; the height is ≤ 1080; the selected audio codec is in {aac, ac3, eac3, mp3}; the selected audio stream is the **first** audio stream (the box cannot switch tracks); no subtitle is selected, or it is a text subtitle the app draws (§6g); and `bitrate` is under the link cap (relay: 2000 kbps).
  - **Direct stream** (`directPlay=0&directStream=1&directStreamAudio=1`) when the video is fine but the audio, container or track choice is not. The server copies the H.264, copies the selected audio if the target allows it, and otherwise converts it to aac/ac3. This is cheap for the server.
  - **Transcode** (`directPlay=0&directStream=0`) for everything else, including any subtitle burn.

### 6b. `GET /video/:/transcode/universal/start.m3u8` params (all in the query string)
| Param | Value | Source |
|---|---|---|
| `path` | `/library/metadata/{ratingKey}` | [PMS][base] |
| `mediaIndex` / `partIndex` | `0` / `0` (index into `Media[]` / `Part[]`; -1 = server picks / join parts) | [PMS][base] |
| `protocol` | `hls` (`http` for the mkv fallback) | [PMS] |
| `directPlay`, `directStream`, `directStreamAudio` | `0`/`1` per §6a | [PMS] |
| `hasMDE` | `1` only with a client-validated direct play | [PMS][pkc-pf] |
| `fastSeek`, `copyts` | `1`, `1` (not in the spec, but used by every client) | [base][pkc-pf][p4k] |
| `videoResolution` | `1920x1080` / `1280x720` (WxH form) | [base][p4k] |
| `videoQuality` | `0..100` (e.g. `100`) | [PMS][p4k] |
| `maxVideoBitrate` | kbps, e.g. `8000`, relay `2000`. Legacy; the spec lists `videoBitrate`/`peakBitrate`, and Plezy also adds `add-limitation(...name=video.bitrate&value=N)` | [base][p4k][plezy] |
| `subtitles` | `none` (no sub) or `burn` (sub selected), also `auto|sidecar|embedded|segmented` | [PMS] |
| `subtitleSize`, `audioBoost` | `100`, `100` | [PMS] |
| `location` | `lan` or `wan` (`cellular` exists) | [PMS] |
| `offset` | resume point in **seconds** (`viewOffset/1000`) | [PMS] |
| `mediaBufferSize` | KB, e.g. `102400` ("could make the difference between transcoding and direct play") | [PMS][plezy] |
| `autoAdjustQuality` | `0` | [PMS] |
| `session` | per-playback UUID: the transcode session id used by stop/ping. The spec names it `transcodeSessionId`; whether the two are the same is **UNVERIFIED** | [pkc-pf][p4k][plezy] |
| `X-Plex-Session-Identifier` | a second per-playback UUID, also sent on `/:/timeline` | [PMS][plezy] |
| `X-Plex-Client-Profile-Name`, `X-Plex-Client-Profile-Extra`, `X-Plex-Platform=Generic`, `X-Plex-Client-Identifier`, `X-Plex-Product`, `X-Plex-Token` | as in §1 and §6a | [plezy] |

- The response is a master playlist whose variant is relative: `session/<id>/base/index.m3u8` [PMS]. Whether segment URLs need the token is **UNVERIFIED**: if they return 401, check that the player resolves relative URLs against a start URL that carries `X-Plex-Token`.
- `offset` combined with `copyts=1`: whether the box's `MediaPlayer.position` starts at 0 or at `offset` is **UNVERIFIED**. Measure it, and always report the absolute time on the timeline.

### 6c. Direct play URL
`{base}{Part.key}?X-Plex-Token=<accessToken>`, e.g. `http://192.168.1.10:32400/library/parts/827/1434341184/file.mkv?X-Plex-Token=…` [PMS `/library/parts/{id}/{changestamp}/{filename}`][video `url()`]. The server guarantees bandwidth "at least the bandwidth reservation given in the decision". Without a decision it makes an ad-hoc one that "may be removed in the future" [PMS], so call the decision with `directPlay=1` first. To resume, seek locally to `viewOffset` ms.

### 6d. Picking audio and subtitles (server-side, because the box cannot switch tracks)
`PUT /library/parts/{partId}?audioStreamID={id}&allParts=1`, and/or `subtitleStreamID={id}` (`0` = none) [PMS][media][pkc-pf]. The selection is **stored per user** and becomes the default next time. The transcoder burns the part's *stored* subtitle selection and ignores a `subtitleStreamID` passed to `start` [plezy]. So PUT first, then run the decision and start.

### 6e–f. Stop and keepalive
- Stop: `GET /video/:/transcode/universal/stop?session=<session>` [pkc-km], plus a `stopped` timeline (§7).
- Ping: `GET /video/:/transcode/universal/ping?session=<session>` with every paused timeline. PMS kills idle transcodes, and the stream then returns 404s [plezy][plezy-3268]. Direct play does not need it.

### 6g. Text subtitles drawn by the app (`Plex.subtitleCues`, parser `app/plex/Subs.js`)
- **Sidecar** (Stream has `key`): `GET {key}?encoding=utf-8`, plus `&format=srt` for SAMI, as plex-for-kodi `getSubtitlePath` does [p4k-stream]. The spec documents `encoding`/`format` on `GET /library/streams/{id}.{ext}`, and `501` for a stream that is not a sidecar [PMS]. Fallback: the bare key.
- **Embedded** (no `key`): first `GET /video/:/transcode/universal/decision` with the query below, which opens the session (measured on the real server: without it the next call answers HTTP 400, and the fallback answers 200 with no cues). Then `GET /subtitles/:/transcode/universal/start?path=/library/metadata/{rk}&mediaIndex=0&partIndex=0&protocol=http&directPlay=1&directStream=1&directStreamAudio=1&hasMDE=1&subtitles=sidecar&advancedSubtitles=text&session=<same uuid>` + Generic profile + `add-transcode-target(type=subtitleProfile&context=all&protocol=http&container=srt&subtitleCodec=srt)`, the request the official Plex for LG app sends next to a direct play [lg]; Plex Web does decision then this call [PMS]. `advancedSubtitles=text` turns ASS into text [PMS]. Fallback: the same query on `/video/:/transcode/universal/subtitles` [PMS][asb]. Then `stop?session=`. The server reads the whole file to extract the track, so the timeout is 120 s; playback does not wait for it (PlayerPage starts at once and draws the cues when they come, or switches once to a burn-in transcode if they fail). Box log line: `Subs: <codec> <source> HTTP <status> -> <n> cues, <bytes> bytes`.
- The track used is the part's stored selection (§6d), so `selectStreams` first.

### 6h. Offline copy converted for the box (`Plex.convert`, download queue)
When `Plex.boxCanPlay` says no (HEVC, 10-bit, level > 4.1, audio track not first...), Disk.qml asks Plex for a box-ready copy before the Freebox downloads it. Unverified on a real PMS yet; every step logs `Plex conversion: ...` on the box.
1. `POST /downloadQueue` → `MediaContainer.DownloadQueue[0].id` (one queue per client and user).
2. `POST /downloadQueue/{q}/add?keys=/library/metadata/{rk}&path=<same>&mediaIndex=0&partIndex=0&protocol=http&context=static&directPlay=0&directStream=1&directStreamAudio=1&videoResolution=1920x1080&maxVideoBitrate=10000&subtitles=none&session=<uuid>&transcodeSessionId=<same>` + Generic profile with the `context=static` H.264 target → `MediaContainer.AddedQueueItems[0].id`. `X-Plex-Platform: Generic`, as for every transcode request.
3. `GET /downloadQueue/{q}/items/{i}` → `DownloadQueueItem[0].status` (deciding, waiting, processing, available, error, expired) and `TranscodeSession.progress` (0–100). The button shows « Conversion par Plex : NN % ».
4. `available`: the Freebox downloads `GET /downloadQueue/{q}/item/{i}/media` (503 until ready) into a folder named `<title> (version Freebox) [tag]`; the player treats that copy as box-ready.
5. Once the Freebox task is done (or the copy deleted): `DELETE /downloadQueue/{q}/items/{i}` frees the file on the server.

## 7. Progress, resume, watched
- `POST /:/timeline?ratingKey=1049&key=/library/metadata/1049&state=playing&time=<ms>&duration=<ms>`, plus `X-Plex-Client-Identifier` (required) and `X-Plex-Session-Identifier` [PMS]. `state` is one of `playing|paused|stopped|buffering`. python-plexapi uses GET and adds `identifier=com.plexapp.plugins.library`, so GET is accepted too [base].
- Interval: "whenever the play state changes, or … every 10 seconds on a LAN/WAN" [PMS]. Clamp `time ≤ duration`, or PMS returns 400 [p4k-np]. If the response carries `terminationCode`/`terminationText` (e.g. `2006` admin stop), stop playback and do not keep sending heartbeats [PMS][plezy].
- Watched: PMS marks an item played by itself from timelines at the **90 %** threshold (default; or at the credits marker if earlier) [lib]. Manual mark: `PUT /:/scrobble?key=<ratingKey>&identifier=com.plexapp.plugins.library` ("responds to GET … applications should use PUT"). Undo with `/:/unscrobble` [PMS][played].
- Resume from `viewOffset` (ms): HLS uses `offset=viewOffset/1000`, direct play seeks [PMS].

## 8. Gotchas for a weak TV client
- **Burn-in = full video transcode** on the server's CPU, and hardware encoding may not apply [dpds][subs]. `directPlay=1` with `subtitles=burn` is rejected with HTTP 400 [plezy].
- **Image subtitles** (PGS, VobSub): "For the majority of apps, both VOBSUB and PGS subtitles will require the video to be transcoded to burn in". Only SRT/SMI/SSA/ASS/WebVTT are fully supported as text [subs]. The box cannot select subtitle tracks, so the app draws text subtitles itself (§6g, `subtitles=none`) and only **image subtitles mean `subtitles=burn`**.
- **HTTPS to `*.plex.direct`**: these are Let's Encrypt certificates for `IP-dashed.<hash>.plex.direct` and need SNI. Router or ISP DNS-rebinding protection can block LAN resolution [secure]. The box's TLS and CA store are **UNVERIFIED**. By default the server is "Preferred", which accepts plain http on the LAN [secure], so use local http first (§3).
- **Relay**: "limited to 2 Mbps maximum for streams", Plex Pass included [relay]. Use `location=wan`, `maxVideoBitrate=2000` and `videoResolution=1280x720`.
- **HEVC / Hi10P / H.264 above L4.1 / 4K / TrueHD / DTS-HD**: keep them out of direct play so the server transcodes them (§6a). With several `Media[]` versions, pick the most compatible one as `mediaIndex`.
- **JSON**: always send `Accept: application/json`, coerce types, and use `includeFields`/`excludeElements` to keep big lists small [PMS].
- **Rate limits**: plex.tv documents `429` (nonce endpoint) [auth]. Poll the PIN at most once per second. No PMS limit is documented (**UNVERIFIED**), but still throttle image and paging bursts on the box.
- **Tokens in URLs** (`MediaPlayer`, `Image`): never log full URLs.

## Sources
- [PMS] https://developer.plex.tv/pms/ (official OpenAPI 1.2.5: Headers, Content Types, Pagination, Response Customization, endpoint schemas and examples)
- [auth] https://developer.plex.tv/pms/#section/API-Info/Authenticating-with-Plex · [profile] https://developer.plex.tv/pms/#section/API-Info/Profile-Augmentations
- [myplex] https://github.com/pkkid/python-plexapi/blob/master/plexapi/myplex.py · [base] …/plexapi/base.py (`getStreamURL`, `updateTimeline`, paging) · [media] …/plexapi/media.py · [server] …/plexapi/server.py · [library] …/plexapi/library.py · [video] …/plexapi/video.py · [played] …/plexapi/mixins/played_unplayed.py
- [lp-spec] https://github.com/LukasParke/plex-api-spec/blob/main/plex-api-spec.yaml (community plex.tv spec: `/pins`, `PlexDevice`)
- [pkc-pf] https://github.com/croneter/PlexKodiConnect/blob/python3/resources/lib/plex_functions.py · [pkc-km] …/resources/lib/kodimonitor.py · [pkc-var] …/resources/lib/variables.py
- [p4k] https://github.com/plexinc/plex-for-kodi/blob/master/lib/_included_packages/plexnet/plexplayer.py · [p4k-res] …/plexnet/plexresource.py · [p4k-np] …/plexnet/nowplayingmanager.py
- [plezy] https://github.com/edde746/plezy/blob/main/lib/services/plex_client.dart · [plezy-auth] …/lib/services/plex_auth_service.dart · [plezy-3268] https://github.com/edde746/plezy/issues/3268
- [qtxhr] https://github.com/qt/qtdeclarative/blob/5.15/src/qml/qml/qqmlxmlhttprequest.cpp
- [relay] https://support.plex.tv/articles/216766168-accessing-a-server-through-relay/ · [secure] https://support.plex.tv/articles/206225077-how-to-use-secure-server-connections/
- [p4k-stream] https://github.com/plexinc/plex-for-kodi/blob/master/lib/_included_packages/plexnet/plexstream.py · [lg] https://forums.plex.tv/t/webos-no-subtitles/922752 (logged request URLs) · [asb] https://github.com/killergerbah/asbplayer/issues/531
- [subs] https://support.plex.tv/articles/200471133-adding-local-subtitles-to-your-media/ · [dpds] https://support.plex.tv/articles/200250387-streaming-media-direct-play-and-direct-stream/ · [lib] https://support.plex.tv/articles/200289526-library/
