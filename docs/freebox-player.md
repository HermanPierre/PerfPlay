# Freebox Player Révolution: video playback facts (for the player screen)

Paths are relative to the repo root. The local `sdk/libfbxqml` clone is from **2014-07-31**, and its README calls it "preliminary" (`git log`; `sdk/libfbxqml/README`). The box runs a newer, unpublished fbx library: plugin errors are "normal, the library used on the box is not shipped" ([plugin#10, rawoul (Free)](https://github.com/fbx/freebox-qtcreator-plugin/issues/10)). `miniplay` uses members that do not exist locally (`status.curPos`, `debugOsd`, `encrypted`, `Base64`). Read the local fbx code as a guide to the on-device API, not as its definition.

## 1. Which type to use

| Option | Status | Evidence |
|---|---|---|
| **QtMultimedia `MediaPlayer` + `VideoOutput`**, or `Video` | **Public, documented. Use this.** | [player.html](https://dev.freebox.fr/sdk/player.html) lists "widgets QML de QtMultimedia". Used by `rss_video/main.qml:3,77-110` and `appletrailers/main.qml:3,7-11` |
| `fbx.media.VideoPlayer` / `View` / `VideoSeekController` | **Restricted API**: "for Freebox' internal use only", for "certain classes of applications (Video on Demand, TV…)" | [libfbxqml index](https://dev.freebox.fr/sdk/libfbxqml/), [video_player.html](https://dev.freebox.fr/sdk/libfbxqml/priv/media/video_player.html). In 2022 a 3rd-party dev got `fbx.os.mms not found` ([libfbxqml#2](https://github.com/fbx/libfbxqml/issues/2)). `miniplay` still uses it, with the undocumented manifest capability `"fbxbus": "required"` (`miniplay/manifest.json:12`). **UNVERIFIED** whether a FreeStore app may use it |
| `App.urlOpen(url, mime)`: hand off to the system media player | Works, but you lose control of playback | `url_open/main.qml:35`. Your app is closed and there is no way back ([libfbxqml#2](https://github.com/fbx/libfbxqml/issues/2)). An app chooser pops up with "Lecteur multimédia / Téléchargements" ([FS#41143](https://dev.freebox.fr/bugs/proj13)) |

Import lines used by the samples: `import QtMultimedia 5.5` (`rss_video/main.qml:3`), `import QtMultimedia 5.0` (`appletrailers/main.qml:3`), `import QtQuick 2.4` to `2.7` (always with `import fbx.application 1.0`), `import fbx.media 1.0 as Media` (`miniplay/player.qml:2`), `import fbx.cdm 1.0` (`miniplay/miniplay.qml:4`).

Native modules that exist only on the box (no QML source, so they fail on a desktop):
- `fbx.os.mms` (`Mms`, `libfbxqml/fbx/media/view.qml:5`), `fbx.wl` (`ForeignSurface`, `video_player.qml:4`), `fbx.cdm`, `fbx.system` (`screensaver/settings.qml:2`), `fbx.inapp` (`in_app/main.qml:4`), `QtWebKit 3.0` (`oauth2/pages/login.qml:2`)
- `Media.VideoSeekController` (not in the local `fbx/media/qmldir`) and the global `App` object: `App.urlOpen`, `App.notifyUser` (`rss_video/main.qml:89`)
- C++ is not allowed: "non ce n'est pas possible" ([qmlapps_examples#1](https://github.com/fbx/qmlapps_examples/issues/1), Free, 2025)

```qml
// rss_video/main.qml:77-103 (official sample)
MediaPlayer { id: player; autoLoad: true; autoPlay: true
    onPlaying: { loading.visible = false; }
    onErrorChanged: { if (error !== MediaPlayer.NoError) App.notifyUser(errorString); } }
VideoOutput { id: video; source: player; anchors { left: list.right; right: parent.right; top: parent.top; bottom: parent.bottom } }
// toggle: if (player.playbackState == MediaPlayer.PlayingState) player.pause(); else player.play();   (line 58)
```

## 2. API

**QtMultimedia 5.15 `MediaPlayer`** ([Qt doc](https://doc.qt.io/qt-5/qml-qtmultimedia-mediaplayer.html)):
- Properties: `source`, `autoPlay`, `position`, `duration`, `seekable`, `bufferProgress`, `playbackRate`, `volume`, `muted`, `hasVideo`, `metaData.*`
- `status`: NoMedia, Loading, Loaded, Buffering, Stalled, Buffered, EndOfMedia, InvalidMedia
- `playbackState`: PlayingState, PausedState, StoppedState
- `error`: NoError, ResourceError, FormatError, NetworkError, AccessDenied, ServiceMissing; plus `errorString`
- Methods: `play()`, `pause()`, `stop()`, `seek(ms)`. Signals: `playing`, `paused`, `stopped`, `error(error, errorString)`
- **No audio or subtitle track selection in Qt 5**. Track APIs only exist in Qt 6.

What another developer reported on a **Devialet 1.5.26, not a Révolution** ([FS#41328](https://dev.freebox.fr/bugs/task/41328), no answer from Free, **UNVERIFIED** here):
- A MKV H.264/AAC seeks correctly over normal HTTP Range requests.
- With `chunked` transfer, the player reports `seekable=true` and `duration=0` and ignores `seek()`.
- `VideoOutput.orientation` changes the cropping, but the picture keeps its orientation.

**fbx.media.AudioPlayer/VideoPlayer (restricted)** ([audio_player.html](https://dev.freebox.fr/sdk/libfbxqml/priv/media/audio_player.html), local equivalent `libfbxqml/fbx/media/view.qml:18-127`):
- Methods: `urlOpen(url, properties)`, `play()`, `pause()`, `playPause()`, `stop()`, `close()`, `seek(position, unit, whence)` (ms from the start by default), `setMediaKeys()`
- `mediaState`: none, loading, ready, ended. Local code also has `buffering` and `error` (`player_timeline.qml:116-117`, `miniplay/player.qml:80`).
- `playbackState`: stop, pause, play
- Other properties: `position`/`duration` (ms), `autoplay`, `subtitleUrl` (external subtitles), `metadata`, `parentalRating`, `scalingMode` (letterbox, panscan, fullscreen, anamorphic)
- **Tracks exposed**: `audioList`, `videoList`, `subtitleList` (ListModels). Audio entries have `codec`, `channelCount`, `language`, …; subtitle entries have `codec`, `type`, `language`. Select with `currentAudioIndex`, `currentVideoIndex`, `currentSubtitleIndex` (-1 = none). `streamMenu` is a ready-made selection menu.
- Signals: `error(error, fatal)`, `ended()`, `*ListUpdated()`, `firstPicture()`, `encrypted(initDataType, initData)` (Widevine through `fbx.cdm`)
- Error names: `UnknownStream`, `ConnectFailed`, `Timeout`, `NotEnoughBandwidth`, `Morality`, `DashMpdFetch`, … (`miniplay/video_error.qml:15-45`)
- URL schemes: `dash+https://…mpd` (`miniplay/miniplay.qml:40`). No scheme is documented for HLS.

```qml
// miniplay/player.qml:35-47 (on-device API differs from the 2014 local lib: status is an object)
Media.VideoSeekController { id: vsc; focus: true
    playerPosition: player.status.curPos - player.status.minPos
    duration: player.status.maxPos - player.status.minPos
    onSeek: { var newPos = Math.min(parseFloat(player.status.minPos) + position, parseFloat(player.status.maxPos)); player.seek(newPos) }
    onPlayPause: player.playPause() }
```

**Hardware layer**:
- `Application` is a `Window` with `color: "transparent"` that goes full screen (`libfbxqml/fbx/application/application.qml:14,44-46`).
- `fbx.media.VideoPlayer` draws the video on a `ForeignSurface { z: -1; name: mms.handle }` and sets `mms.bbox` to the item's rectangle (`video_player.qml:15-28`). The video is therefore a separate plane behind the QML, and the item only positions it. The doc says geometry changes are "followed with a small latency", so it is impractical for animation ([video_player.html](https://dev.freebox.fr/sdk/libfbxqml/priv/media/video_player.html)).
- **UNVERIFIED** whether QtMultimedia `VideoOutput` uses the same plane. The orientation behaviour reported in FS#41328 is consistent with an overlay.
- Practical rule: keep the OSD transparent or semi-transparent, and avoid opaque full-screen rectangles over the video.
- `Application.onFrameSwapped` fires on each displayed frame (`frameswap/README.md`).

## 3. Remote control keys

Values confirmed by `qmlkeys/main.qml:19-70`, which prints the code of any key, so run it on the box to fill the gaps:

| Button | Qt key |
|---|---|
| OK | `Qt.Key_Return` |
| Back | `Qt.Key_Back`. `Application` swallows Back and Escape at its root (`application.qml:31-39`). |
| Arrows | `Key_Up`, `Key_Down`, `Key_Left`, `Key_Right` |
| 0-9 | `Key_0` to `Key_9` |
| Play/Pause | `Key_MediaTogglePlayPause` |
| Record | `Key_MediaRecord` |
| Blue | `Key_Search` (search) |
| Green | `Key_Menu` (menu): `Keys.onMenuPressed` in `miniplay/player.qml:74` |
| Yellow | `Key_Help` on the real box (0x01000058, logged 2026-12-18); the qmlkeys sample says `Key_Info` |

Free's own player OSD also handles `Key_Help` (toggle info panel) and `Key_Return` (`player_timeline.qml:142-163`).

**UNVERIFIED** (no sample confirms these). The Player accepts these HID usages ([freebox_player_codes.html](https://dev.freebox.fr/sdk/freebox_player_codes.html)): Stop 0xb7, FF 0xb3, Rewind 0xb4, Next 0xb5, Previous 0xb6, Play 0xb0, Prog+/- 0x9c/0x9d, Info 0x209, Back 0x204. There are also next video/audio/subtitle track keys 0x171/0x173/0x175. By the usual Linux mapping these should arrive as `Key_MediaStop`, `Key_AudioForward`, `Key_AudioRewind`, `Key_MediaNext`, `Key_MediaPrevious`, `Key_MediaPlay`, and `Key_ChannelUp`/`Key_ChannelDown` (or `Key_PageUp`/`Key_PageDown`). Verify them with qmlkeys.

## 4. Hardware decoding (Player Révolution, `Device.model == "fbx6hd"`, [device.html](https://dev.freebox.fr/sdk/libfbxqml/pub/system/device.html))

**SoC and memory**:
- Intel Atom CE4100 "Sodaville" at 1.2 GHz ([Free press kit 2010](https://www.freenews.fr/IMG/pdf/DP_Freebox_Revolution_141210.pdf)). A teardown found a CE4150 and **1 GB DDR3** ([Clubic](https://www.clubic.com/connexion-internet/fai-free-box-freebox/freebox-v6/article-391780-1-test-freebox-v6-player.html)).
- Output is HDMI 1.3, up to **1080p60**. No 4K, no HDR.

**Video** ([Intel CE4100 brief](https://www.cnx-software.com/pdf/Intel_Atom_CE4100_Product_Brief.pdf)):
- **H.264 HP@L4.1** (2 streams). High profile is 8-bit, so **no Hi10P**.
- MPEG-2 MP@HL (x2), VC-1 AP@L1-L3 (x2), MPEG-4 Part 2 ASP (x1, DivX/Xvid). Free also lists DivX 3 (MS-MPEG4).
- **No HEVC**: the hardware can't do it and no update will add it ([universfreebox forum](https://forum.universfreebox.com/viewtopic.php?t=66787), [toosurtoo 2023](https://freebox.toosurtoo.com/forum/player-revolution/quel-sortie-quel-conteneur-pour-etre-sur-d-etre-lu-sur-le-player-de-la-revolution-t27442.html)).
- **No VP9, no AV1**: the 2009 SoC is not listed for either (inference).

**Audio** (list by Free developer A. Vrac, 2011, [freenews](https://www.freenews.fr/freebox/la-liste-des-formats-multimedia-lus-sur-freebox-v6-9916)):
- Decoded: AAC, AC3 (downmix 2.0), E-AC3 (downmix 2.0), DTS core (downmix 2.0), FLAC, MP2, MP3, Vorbis.
- HDMI passthrough: AAC, AC3, E-AC3, TrueHD, DTS, DTS-HD MA/HRA. S/PDIF: AC3 and DTS only.
- **Opus: not listed (assume no, UNVERIFIED).** Open bug "MKV avec piste Atmos impossible" ([FS#40774](https://dev.freebox.fr/bugs/proj10), 2026).

**Containers**: AVI, FLV, **Matroska**, MOV, **MP4**, MPEG-PS, **MPEG-TS**, OGG, WAV (same source). Forum users report some MP4 files failing; treat as anecdotal.

**Streaming and bitrate**:
- **HLS: UNVERIFIED.** No doc or sample mentions it for QML. fbx.media shows only `dash+https`.
- **Max bitrate: UNVERIFIED.** The H.264 L4.1 High profile ceiling is 62.5 Mb/s (spec), and the Server-to-Player link is gigabit.
- Existence proof: "P2f", a 3rd-party Plex client on the FreeStore since 2017, does DirectPlay plus transcoding ([freenews](https://www.freenews.fr/non-classe/on-a-teste-p2f-client-plex-freebox-revolution)).

## 4b. Player Devialet (Freebox Delta) and Freebox One

- **Model**: `fbx7hd-delta` from the Freebox OS player API ([FS#40136](https://dev.freebox.fr/bugs/task/40136)); the One is
  `fbx7hd` (openHAB `PlayerManager.DeviceModel`). The app reads `Device.model` (fbx.system) and treats any `fbx7*` as 4K.
- **SoC**: Qualcomm Snapdragon APQ8098 (835), 2 GB, **4K HDR10**, HDMI 2.0b ([Free user guide](https://assistance.cdn.scw.iliad.fr/Userguide_Freebox_Delta_Player_Devialet_9f5dd54f62.pdf)).
  4K H.265 and VP9 files play since firmware 1.0.13 ([freenews 2020](https://www.freenews.fr/non-classe/tour-promesses-freebox-delta-18-mois)).
- **Audio**: DTS decode + passthrough since 1.2.3; AC3/E-AC3/Atmos passthrough in the file explorer ([blog p=10822](https://dev.freebox.fr/blog?p=10822)).
- **UNVERIFIED**: that QtMultimedia `MediaPlayer` reaches the HEVC/VP9 decoders (the facts above are Free's own player);
  MPEG-2 / VC-1 / MPEG-4 support on that chip. The app sends those to Plex.
- **Any Player** (other models, unchecked codecs): after a refused direct play the app keeps to H.264 up to 1080p with
  AAC/AC3 until it restarts (`Plex.markDirectBroken`). `Device.model` = `fbx6hd` measured on the Révolution (2026-12-18).

## 5. Qt version and performance

**Version history**: Qt 5.5 to 5.9 in Player 1.3.15 ([blog p=5388](https://dev.freebox.fr/blog/?p=5388), 2019). **Qt 5.15 since Player Révolution 1.3.29** ([blog p=10877](https://dev.freebox.fr/blog/?p=10877), 2022-10-17), confirmed by Free's rawoul ([plugin#7](https://github.com/fbx/freebox-qtcreator-plugin/issues/7)).

**Imports and language**:
- Qt 5.15 implies a maximum of `QtQuick 2.15` / `QtMultimedia 5.15` (**UNVERIFIED** on the box). The highest imports the samples use are `QtQuick 2.7` and `QtGraphicalEffects 1.12` (`screensaver/bouncing.qml:1,4`).
- ES6 `let` works on the box (`miniplay/miniplay.qml:9`). **UNVERIFIED** whether QtQuick.Controls 2 is installed.

**Memory and layout**: 1 GB RAM is shared with video decode (§4). The local `UiScaler` lays out at **720 px logical height** and scales to the screen (`application/ui_scaler.qml:8-12`). On the box the app gets **1227×685** logical px (architecture.md v1.2); `fbx.py local` lays out at that size. No official image-cache, texture or GridView limit was found (**UNVERIFIED**).

**Poster grid pattern**: `Image { asynchronous: true; fillMode: Image.PreserveAspectCrop; opacity: status == Image.Ready }` in a GridView delegate with 134x193 cells (`appletrailers/main.qml:32-52`). Recommended, not tested on the box: set `sourceSize` to the cell size, and ask Plex for thumbnails already resized to it.

## 6. HTTP and HTTPS

**Raw XMLHttpRequest**, with `responseType = "json"` (`miniplay/miniplay.qml:10-34`):
```qml
let xhr = new XMLHttpRequest();
xhr.onreadystatechange = function() { if (xhr.readyState !== XMLHttpRequest.DONE) return; /* xhr.status, xhr.response */ };
xhr.open('POST', urlstr); xhr.setRequestHeader('Content-Type', 'application/json'); xhr.responseType = "json"; xhr.send(msg);
```

**`fbx.web` helpers**:
- `Http.Transaction.factory({method, url, headers}).send()` returns a `fbx.async` Deferred, used with `.then(function(response){ response.jsonParse() / xmlParse() })` (`http/main.qml:29-46`).
- It is a thin wrapper over `XMLHttpRequest` (`libfbxqml/fbx/web/http.js:275,454-467`).
- The module also provides `Rest`, `JsonRpc`, `Oauth` and `Xml` (`fbx/web/qmldir`). `XmlListModel` with an `https` source also works (`rss_video/main.qml:15`).

**HTTPS with public CAs**: the official samples rely on it (`https://dev.freebox.fr` in `http/main.qml:31`, an appspot license server in `miniplay.qml:26`).

**No way to accept a bad certificate**: QML XHR has no ignore-SSL-errors API and C++ is not allowed (§1), so self-signed certificates and `https://<IP>` cannot work (inference). **UNVERIFIED** whether certificate failures surface as `status 0`.

**`*.plex.direct`**:
- Each server gets a wildcard certificate issued by **Let's Encrypt** (curl output "issuer: Let's Encrypt R3" in a [Plex forum post](https://forums.plex.tv/t/ssl-cert-warning-with-wrong-sni-name/753533); "swapped DigiCert for LetsEncrypt" in [this thread](https://forums.plex.tv/t/how-does-the-client-use-the-domain-name-to-connect-directly-to-the-pms/892536)).
- **UNVERIFIED**: whether the Player trusts ISRG Root X1, and whether the Freebox DNS blocks LAN answers for `192-168-x-y.<hash>.plex.direct` (DNS-rebinding protection, see [Plex support](https://support.plex.tv/articles/206225077-how-to-use-secure-server-connections)).
- Fallback: `http://<LAN-IP>:32400` when the server's "Secure connections" setting is "Preferred".

**Manifest**: `net_lan` (LAN) and `net_wan` (internet) capabilities ([manifest.html](https://dev.freebox.fr/sdk/manifest.html)). The app already declares both.

## Biggest unknowns (test on the box first)

1. Does QtMultimedia on the Révolution play a Plex DirectPlay URL (MKV/MP4 over HTTP Range) through the hardware decoder, and does it play Plex HLS (`.m3u8`)?
2. Can a FreeStore app import `fbx.media` (with `fbxbus`)? It is the only path to audio and subtitle track selection.
3. Does HTTPS to `*.plex.direct` work (CA trust, DNS rebinding)?
4. The Qt key codes for Stop, FF, REW, Next, Prev and Prog+/-: run the `qmlkeys` sample.
