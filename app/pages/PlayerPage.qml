import QtQuick 2.7
import QtMultimedia 5.5
import "../components"
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef
import "../plex/Subs.js" as Subs

FocusScope {
    id: page
    anchors.fill: parent

    property var stack
    property bool videoPage: true
    property var item
    // One Plex playback session per title: quality changes and seeks restart the stream under the same id, so the server
    // (and Tautulli) sees one stream, not one per restart.
    property string playId: ""
    onItemChanged: playId = Plex.uuid()
    property real offsetMs: 0

    property bool alive: true
    property var p: null            // current Plex.playback() result, null when no session
    property var localUrls: []      // offline copy on the Freebox disk: URLs tried in order, then Plex for a linked item
    property int localAt: 0
    readonly property bool local: localUrls.length > 0
    readonly property bool linked: !!(item && item.ratingKey)   // a Plex item, not a bare file from Téléchargements
    property bool failed: false
    property bool switching: false
    property real resumeMs: 0       // absolute position kept when the session ends (error screen, retry)
    property real pendingSeek: -1   // direct play: target shown/reported until the position gets near it
    property real seekFrom: -1      // position when that seek was sent, -1 = not sent yet (media not seekable)
    property int seekChecks: 0      // seekCheck rounds for the current pendingSeek
    property real seekTarget: -1    // user seek waiting for the 700 ms debounce
    property bool latched: false    // first progress seen (transcode: offset rule decided then)
    property bool addOffset: false
    property int maxKbps: 0         // chosen quality cap, 0 = original
    property bool menuOpen: false
    property int menuTab: 0         // 0 audio, 1 subtitles, 2 quality
    property var menuModel: []
    property string switchText: ""
    property real holdStart: 0
    property real lastKey: 0
    property int lastKeyCode: 0
    property bool epOpen: false     // episode strip (Down from the OSD)
    property int epRow: 1           // strip row with focus: 0 buttons, 2 seasons, 1 tiles (top to bottom: 0, 2, 1)
    property int epBtn: 0
    property var episodes: []       // Plex.children(season), cached for the season
    property string epSeason: ""    // season of episodes, "" = not loaded (or failed: next open retries)
    property var seasons: []        // Plex.children(show): the strip's season row, loaded once per show
    property string seasonsOf: ""   // show of seasons
    property int seasonIdx: -1      // season shown in the tiles
    property string epWant: ""      // episode being switched to: the last OK wins
    property int upState: 0         // next-episode card: 0 armed, 1 resolving or shown, 2 cancelled/done
    property var upNext: null       // episode on the card
    property int upCount: 5
    property real convertedMs: 0    // transcode: absolute ms Plex has converted, polled only while the OSD shows
    property string details: ""     // transcode: Plex's decision (Plex.decisionText), "" until it answers
    property string localInfo: ""   // Freebox copy: what the file holds (localText)
    property var cues: []           // app-drawn text subtitle of the selected track, [] = none (or the server burns it)
    property bool drawSubs: false   // the app draws the selected text subtitle (cues loaded or loading): no burn-in
    property string localDir: ""    // bare file from Téléchargements: its folder, for the subtitles kept with it (Disk.subs)
    property var localSubs: []      // bare file: those subtitles, chosen in the menu without the Plex server
    property string localSubId: ""  // bare file: the one drawn, "" = none
    readonly property bool canEpisodes: !!item && item.type === "episode" && !!item.parentRatingKey
    readonly property int epCur: {
        for (var i = 0; item && i < episodes.length; ++i)
            if (episodes[i].ratingKey == item.ratingKey)
                return i;
        return -1;
    }
    readonly property var epButtons: {
        var b = [];
        if (epCur > 0)
            b.push({ text: "Épisode précédent", idx: epCur - 1 });
        if (epCur >= 0 && epCur < episodes.length - 1)
            b.push({ text: "Épisode suivant", idx: epCur + 1 });
        return b;
    }
    // Card time: credits marker start (only if the metadata carries markers), else 30 s before the end.
    readonly property real upAt: {
        var c = ((item && item.Marker) || []).filter(function (m) { return m.type === "credits"; }).pop();
        return c && +c.startTimeOffset > 0 ? +c.startTimeOffset : durationMs - 30000;
    }
    readonly property var qualities: [
        { id: 0, label: "Originale" }, { id: 20000, label: "20 Mb/s · 1080p" }, { id: 12000, label: "12 Mb/s · 1080p" },
        { id: 8000, label: "8 Mb/s · 1080p" }, { id: 4000, label: "4 Mb/s · 720p" }, { id: 2000, label: "2 Mb/s · 720p" }]

    readonly property bool transcode: p !== null && p.protocol !== "direct"
    readonly property bool buffering: player.status === MediaPlayer.Loading
        || player.status === MediaPlayer.Buffering || player.status === MediaPlayer.Stalled
    readonly property real durationMs: (item && Number(item.duration)) || player.duration
    // Absolute ms in the item (transcode positions may restart at 0 after an offset).
    // The binding follows positionChanged (about 1 Hz); nowMs() reads the player live (subtitles).
    readonly property real posMs: nowMs()
    function nowMs() {
        return !p ? resumeMs
            : !transcode ? (pendingSeek >= 0 ? pendingSeek : player.position)
            : !latched ? p.offsetMs
            : player.position + (addOffset ? p.offsetMs : 0);
    }
    readonly property real shownMs: seekTarget >= 0 ? seekTarget : posMs
    readonly property string plexState: !p ? ""
        : player.playbackState === MediaPlayer.PausedState ? "paused"
        : player.playbackState !== MediaPlayer.PlayingState ? ""
        : buffering ? "buffering" : "playing"
    function start(ms, protocol) {
        if (!alive)
            return;
        if (transcode)
            Plex.stopTranscode(p.session);
        // HLS fails on the real box (measured), so transcodes start with progressive http
        var subs = drawSubs;   // the app draws them: no burn, direct play stays possible
        var r = local ? { url: localUrls[localAt], protocol: "direct", offsetMs: ms, session: Plex.uuid(), id: playId }
            : Plex.playback(item, { offsetMs: ms, maxVideoBitrate: maxKbps, clientSubs: subs, id: playId,
                protocol: protocol || (!maxKbps && Plex.canDirectPlay(item, false, subs) ? "direct" : "http") });
        if (local) console.log("Player: local candidate", localAt);
        localInfo = local ? localText() : "";
        p = r && r.url ? r : null;
        if (!p) {
            resumeMs = ms;
            return fail();
        }
        latched = false;
        seekFrom = -1;
        pendingSeek = transcode || ms <= 0 ? -1 : ms;
        seekChecks = 0;
        if (pendingSeek >= 0) seekCheck.restart();
        player.source = p.url;
        player.play();
    }

    // Plays at once: the offline copy on the Freebox disk first when it plays like the original (no transcode; a text
    // subtitle is drawn by the app), else Plex; also Plex when the disk has not answered within 3 s.
    // The subtitle cues load meanwhile (loadCues), so nothing waits for the server to extract them.
    function begin(ms) {
        var self = page, it = item, d = DiskRef.get(), conv = !!d && d.convertedFor(it);
        loadCues();
        // Opened from Téléchargements: the copy still has to play like the choice (image subtitle, other language).
        if (local && linked && !Plex.canDirectPlay(it, true, drawSubs, conv))
            localUrls = [];
        if (local || !d || !Plex.downloadPath(it.ratingKey) || !Plex.canDirectPlay(it, true, drawSubs, conv)) {
            if (!local && d && Plex.downloadPath(it.ratingKey)) {   // box log: which direct-play rule kept the copy out
                var pt = Plex.firstPart(it) || {}, v = Plex.streamsOf(pt, 1)[0] || {}, a = Plex.selectedStream(pt, 2) || {};
                console.log("Player: Freebox copy not used:", (Plex.firstMedia(it) || {}).container || pt.container,
                            v.codec, v.height + "p", "bitDepth", v.bitDepth, v.profile, "level", v.level, "| audio", a.codec, a.profile || "",
                            a === Plex.streamsOf(pt, 2)[0] ? "first" : "NOT first", "| subs", (Plex.selectedStream(pt, 3) || {}).codec || "none", drawSubs);
            }
            return start(ms);
        }
        var go = function (u) {
            localWait.cb = null;
            localWait.stop();
            if (!self.alive || self.item !== it || self.p) return;
            self.localUrls = Plex.canDirectPlay(it, true, self.drawSubs, conv) ? u : [];   // the subtitle may have failed meanwhile
            self.localAt = 0;
            self.start(ms);
        };
        localWait.cb = go;
        localWait.restart();
        d.localFor(it.ratingKey, function (u) { if (localWait.cb === go) go(u); });
    }

    // Cues of the selected text subtitle, loaded while playback runs (drawSubs: no burn-in meanwhile). When they cannot
    // be had, playback switches once to the Plex server, which burns the subtitle in. Stale answers are dropped.
    function loadCues() {
        var self = page, it = item, d = DiskRef.get();
        if (!linked) {   // bare file (Téléchargements, also without Plex): the subtitles kept with it, the chosen one on
            cues = [];
            if (d && localDir)
                d.subs(localDir, function (list) {
                    if (!self.alive || self.item !== it) return;
                    self.localSubs = list;
                    self.pickLocalSub(list.filter(function (x) { return x.chosen; })[0] || null);
                });
            return;
        }
        var st = Plex.textSubtitle(it), sid = st ? st.id : 0;
        cues = [];
        drawSubs = !!st;
        if (!st)
            return;
        var got = function (err, list) {
            if (!self.alive || self.item !== it || (Plex.textSubtitle(it) || {}).id !== sid)
                return;
            if (!err && list && list.length) {
                console.log("Player: app subtitles", list.length, "cues");
                self.cues = list;
                return;
            }
            console.log("subtitleCues:", err);
            self.drawSubs = false;
            if (!self.p)
                return;   // begin() still waits for the disk and sees drawSubs
            self.switchText = "Changement de mode de lecture…";
            self.switching = true;
            self.localUrls = [];
            self.start(self.posMs);
        };
        var dir = d && d.available ? Plex.downloadPath(it.ratingKey) : "";
        if (!dir)
            return Plex.subtitleCues(it, got);
        // The file kept with the Freebox copy first: instant, and no extraction by the server (it reads the whole video).
        d.subs(dir, function (list) {
            var f = list.filter(function (x) { return x.id == sid; })[0];
            if (!f || !self.alive) return Plex.subtitleCues(it, got);
            d.subText(f.path, function (text) {
                var c = text ? Subs.parse(text) : [];
                if (!c.length) return Plex.subtitleCues(it, got);
                console.log("Player: subtitles from the Freebox copy");
                got(null, c);
            });
        });
    }

    // Bare file: draws the kept subtitle e ({id, path}), null = none.
    function pickLocalSub(e) {
        var self = page, it = item;
        localSubId = e ? e.id : "";
        cues = [];
        if (e)
            DiskRef.get().subText(e.path, function (text) {
                if (self.alive && self.item === it && self.localSubId === e.id) self.cues = text ? Subs.parse(text) : [];
            });
    }

    // The subtitle line at the live position; Text ignores an unchanged text, so no relayout between cues.
    function showSub() {
        var r = cues.length ? Subs.at(cues, nowMs(), sub.hint) : null;
        sub.hint = r ? r.i : 0;
        sub.atTop = !!(r && r.top);
        sub.text = (r && r.t) || "";
    }

    // timeline "stopped" + stopTranscode, keeps the position for a retry.
    function endSession() {
        if (!p)
            return;
        resumeMs = posMs;
        Plex.timeline(item, "stopped", Math.round(resumeMs), p.id);   // no-op for a bare file
        if (transcode)
            Plex.stopTranscode(p.session);
        p = null;
    }

    function fail() {
        epOpen = false;   // OK on the error screen retries, not the focused episode tile
        menuOpen = false;
        endSession();
        player.source = "";
        switching = false;
        failed = true;
    }

    // direct -> http -> hls -> error; always forward, so each step runs at most once per chain.
    function fallback() {
        if (!alive || !p || failed)
            return;
        if (local) {   // next Freebox share address (LAN ones first, public last), then Plex, then the error screen
            if (localAt + 1 >= localUrls.length) {
                localAt = 0;
                if (!linked)
                    return fail();
                localUrls = [];
                return start(posMs);
            }
            localAt++;
            return start(posMs);
        }
        var order = ["direct", "http", "hls"], from = p.protocol, i = order.indexOf(from);
        if (from === "hls")
            Plex.markHlsBroken();
        if (from === "direct" && !latched)   // never played (not a network stall mid-film): this Player refuses it
            Plex.markDirectBroken();
        if (i < 0 || i === order.length - 1)
            return fail();
        switchText = "Changement de mode de lecture…";
        switching = true;
        start(posMs, order[i + 1]);
        // Plex.js answers http for hls once hls is known broken: same mode again = nothing left to try
        if (p && p.protocol === from)
            fail();
    }

    function part() {
        return Plex.firstPart(item) || {};
    }

    // The current stream has a subtitle burnt in by the server (read the flags: selectStreams has not updated them yet).
    function burnedIn() {
        return transcode && !drawSubs && (part().Stream || []).some(function (s) { return s.streamType == 3 && s.selected; });
    }

    function buildMenu() {
        var list, cur = 0;
        if (!linked) {
            list = [{ id: "", label: "Aucun" }].concat(localSubs.map(function (x) { return { id: x.id, label: x.label }; }));
            cur = localSubId;
        } else if (menuTab === 2) {
            list = qualities.map(function (q) { return { id: q.id, label: q.label }; });
            cur = local ? 0 : maxKbps;   // a Freebox copy plays as it is, whatever cap Plex would use
        } else {
            var type = menuTab === 0 ? 2 : 3;
            var st = (part().Stream || []).filter(function (s) { return s.streamType == type; });
            var sel = st.filter(function (s) { return s.selected; })[0] || (type === 2 ? st[0] : null);
            list = st.map(function (s) {
                return { id: s.id, label: s.extendedDisplayTitle || s.displayTitle || s.language || ("Piste " + s.id) };
            });
            if (type === 3) {
                list.unshift({ id: 0, label: "Aucun" });
                list.push({ id: -1, label: "Rechercher des sous-titres…" });   // online search (SubtitleSearch)
            }
            cur = sel ? sel.id : 0;
        }
        var idx = 0;
        for (var i = 0; i < list.length; ++i)
            if (list[i].id == cur) {
                list[i].current = true;
                idx = i;
            }
        menuModel = list;
        menuList.currentIndex = idx;
    }

    function openMenu() {
        if (local && !linked && !localSubs.length) return;   // audio and quality need the Plex server: a bare file only has its kept subtitles
        epOpen = false;
        menuTab = linked ? 0 : 1;
        buildMenu();
        menuOpen = true;
    }

    // Audio/subtitles: the server applies the choice (the box cannot switch tracks), then playback restarts here.
    function applyChoice(i) {
        var e = menuModel[i], tab = menuTab, at = posMs;
        menuOpen = false;
        if (!linked)
            return pickLocalSub(e && e.id ? localSubs.filter(function (x) { return x.id === e.id; })[0] || null : null);
        if (tab === 1 && e && e.id === -1)
            return subSearch.open(item);
        if (!e || e.current || !p)
            return;
        switchText = "Changement de piste…";
        switching = true;
        if (tab === 2) {
            localUrls = [];   // a local file only has its default tracks: the choice plays from the Plex server
            maxKbps = e.id;
            Plex.rememberQuality(item, e.id);
            return start(at);
        }
        var type = tab === 0 ? 2 : 3, pt = part();
        var burnt = type === 3 && burnedIn(), it = item;
        Plex.selectStreams(pt.id, type === 2 ? e.id : undefined, type === 3 ? e.id : undefined, function (err) {
            if (!alive || item !== it)
                return;   // the next episode started meanwhile: at and pt belong to the previous one
            if (err) {
                console.log("selectStreams:", err);
                switchText = "Impossible de changer de piste.";
                switching = true;   // a position report may have cleared it while the PUT ran
                return noticeTimer.restart();
            }
            (pt.Stream || []).forEach(function (s) {
                if (s.streamType == type)
                    s.selected = s.id == e.id;
            });
            if (type === 2) {
                Plex.rememberTracks(item);
                localUrls = [];   // only now: a failed change keeps the Freebox copy playing
                return start(at);
            }
            subtitleChanged(e.id, burnt, at);
        });
    }

    // Subtitle stream id just selected on the server (menu or online search); burnt = the current stream has one burnt in.
    // Burn-in on or off restarts through begin(): back on the Freebox copy (or direct play) once the app draws it.
    function subtitleChanged(id, burnt, at) {
        Plex.rememberTracks(item);
        var burn = !!id && !Plex.textSubtitle(item);   // an image subtitle: the Plex server burns it in
        if (!burn && !burnt) {
            loadCues();   // same stream mode: only the drawn lines change
            switching = false;
            return;
        }
        endSession();
        player.stop();
        errorTimer.stop();
        if (burn)
            localUrls = [];
        begin(at);
    }

    function retry() {
        failed = false;
        showOsd();
        start(resumeMs);
    }

    function quit() {
        endSession();
        player.stop();
        stack.pop();
    }

    function report() {
        if (alive && p && plexState)
            Plex.timeline(item, plexState, Math.round(posMs), p.id);
    }

    function applySeek() {
        // not while the new source loads: seekable is still true from the previous media and the seek would be lost
        var loading = player.status === MediaPlayer.Loading || player.status === MediaPlayer.NoMedia;
        if (pendingSeek >= 0 && seekFrom < 0 && player.seekable && !loading) {
            seekFrom = player.position;
            player.seek(pendingSeek);
        }
    }

    // A direct-play seek that never lands (measured: a resume on a Freebox copy started at 0 with the OSD time frozen on the
    // target): send it again once, then give up: a linked copy resumes from Plex at that time, a bare file shows where it is.
    // OSD line under "Fichier local": a converted copy holds what Plex.convert asks for (H.264, 1920x1080 at most; a compatible video is copied as is),
    // an original copy the item's own streams.
    function localText() {
        var d = DiskRef.get(), path = linked ? Plex.downloadPath(item.ratingKey) : localDir;
        var ci = d && path ? d.convInfo(d.bare(path)) : null;
        if (ci) return "Copie convertie · Vidéo H.264, 1080p max" + (ci.lang ? " · Audio " + ci.lang : "");
        var t = linked ? Plex.streamsText(item) : "";
        return "Originale" + (t ? " · " + t : "");
    }

    function seekStuck() {
        if (!alive || !p || pendingSeek < 0)
            return;
        if (player.playbackState !== MediaPlayer.PlayingState || player.position <= 0)
            return seekCheck.restart();   // paused or not started yet: nothing to judge
        seekChecks++;
        console.log("Player: seek not landed", seekChecks, "target", pendingSeek, "pos", player.position, "seekable", player.seekable, local ? "local" : p.protocol);
        if (seekChecks < 3) {
            if (player.seekable) {
                seekFrom = player.position;
                player.seek(pendingSeek);
            }
            return seekCheck.restart();
        }
        var t = pendingSeek;
        pendingSeek = -1;
        seekFrom = -1;
        if (local && linked) {
            localUrls = [];
            switchText = "Reprise depuis Plex…";
            switching = true;
            return start(t);
        }
        switchText = "Impossible d'avancer dans ce fichier.";
        switching = true;
        noticeTimer.restart();
    }

    function seekBy(delta) {
        if (!p)
            return;
        var t = (seekTarget >= 0 ? seekTarget : posMs) + delta;
        seekTarget = Math.max(0, durationMs > 0 ? Math.min(t, durationMs - 5000) : t);
        seekTimer.restart();
        showOsd();
    }

    // Holding Left/Right speeds up: 10 s for a press, then a speed that grows with the hold time.
    // A press within 300 ms of the same key counts as held too (remotes that send no auto-repeat flag).
    function holdStep(k, autoRepeat) {
        var now = Date.now(), held = autoRepeat || (k === lastKeyCode && now - lastKey < 300);
        var dt = Math.min(now - lastKey, 500);
        lastKeyCode = k;
        lastKey = now;
        if (!held) {
            holdStart = now;
            return 10000;
        }
        var t = now - holdStart;
        return (t < 1000 ? 30 : t < 2000 ? 90 : t < 3000 ? 240 : t < 5000 ? 600 : 1200) * dt;   // x real time
    }

    function commitSeek() {
        var t = seekTarget;
        seekTarget = -1;   // also with no session: a stale target would freeze the OSD time and stop the watchdog
        if (!alive || !p || t < 0)
            return;
        if (transcode) {
            start(t, p.protocol);
        } else {
            pendingSeek = t;
            seekFrom = -1;
            seekChecks = 0;
            seekCheck.restart();
            applySeek();
            showSub();   // paused: the subtitle timer is not running
        }
    }

    function togglePause() {
        if (player.playbackState === MediaPlayer.PlayingState)
            player.pause();
        else
            player.play();
        showOsd();
    }

    function showOsd() {
        osdTimer.restart();
    }

    function fmt(ms) {
        var s = Math.max(0, Math.floor(ms / 1000)), h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60;
        s = s % 60;
        return (h ? h + ":" + (m < 10 ? "0" : "") : "") + m + ":" + (s < 10 ? "0" : "") + s;
    }

    function epLabel(e) {
        var pad = function (n) { return (n < 10 ? "0" : "") + n; };
        return "S" + pad(+e.parentIndex || 0) + "E" + pad(+e.index || 0) + " · " + (e.title || "");
    }

    function openEpisodes() {
        epOpen = true;
        epRow = 1;
        if (epSeason !== String(item.parentRatingKey))
            loadEpisodes();
        else
            focusNext();
        loadSeasons();
    }

    function loadSeasons() {
        var self = page, show = String(item.grandparentRatingKey || "");
        if (!show || seasonsOf === show)
            return syncSeason();
        seasonsOf = show;
        seasons = [];
        Plex.children(show, function (err, list) {
            if (!self.alive || self.seasonsOf !== show)
                return;
            if (err) {
                console.log("seasons:", err);
                self.seasonsOf = "";   // next open retries
                return;
            }
            self.seasons = list;
            self.syncSeason();
        });
    }

    // The season chip of the tiles' season.
    function syncSeason() {
        seasonIdx = -1;
        for (var i = 0; i < seasons.length; ++i)
            if (String(seasons[i].ratingKey) === epSeason)
                seasonIdx = i;
        if (seasonIdx >= 0)
            seasonList.positionViewAtIndex(seasonIdx, ListView.Contain);
    }

    function closeEpisodes() {
        epOpen = false;
        showOsd();
    }

    // done() runs after success and failure alike (episodes stays empty on failure).
    function loadEpisodes(done, key) {   // key: another season of the show, default the playing episode's
        var self = page, season = String(key || item.parentRatingKey);
        epSeason = season;
        episodes = [];
        syncSeason();
        Plex.children(season, function (err, list) {
            if (!self.alive || self.epSeason !== season)
                return;
            if (err) {
                console.log("children:", err);
                self.epSeason = "";
            } else {
                self.episodes = list;
                self.focusNext();
            }
            if (done)
                done();
        });
    }

    // Focus on the next episode, the current one shown first.
    function focusNext() {
        epList.currentIndex = Math.min(epCur + 1, episodes.length - 1);
        epList.positionViewAtIndex(Math.max(0, epCur), ListView.Beginning);
    }

    // Strip keys; false = not a strip key (play/pause, green key... keep their usual action).
    function epKey(k) {
        var rows = [], i;   // the rows shown, top to bottom
        if (epButtons.length) rows.push(0);
        if (seasons.length > 1) rows.push(2);
        if (episodes.length) rows.push(1);
        i = rows.indexOf(epRow);
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || (k === Qt.Key_Up && i <= 0))
            closeEpisodes();
        else if (k === Qt.Key_Up) {
            epRow = rows[i - 1];
            if (epRow === 0)
                epBtn = epButtons.length - 1;   // "Épisode suivant" when there is one
        } else if (k === Qt.Key_Down) {
            if (i < rows.length - 1)
                epRow = rows[i + 1];   // i = -1 (its row is gone): the top row
        } else if ((k === Qt.Key_Return || k === Qt.Key_Enter) && epRow === 2) {
            if (episodes.length)
                epRow = 1;
        } else if (k === Qt.Key_Left || k === Qt.Key_Right) {
            var d = k === Qt.Key_Right ? 1 : -1;
            if (epRow === 0)
                epBtn = Math.max(0, Math.min(epButtons.length - 1, epBtn + d));
            else if (epRow === 2) {
                var s = seasons[seasonIdx + d];
                if (s)
                    loadEpisodes(null, s.ratingKey);
            } else if (d > 0)
                epList.incrementCurrentIndex();
            else
                epList.decrementCurrentIndex();
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
            var b = epButtons[epBtn];
            playEpisode(epRow === 0 ? b && episodes[b.idx] : episodes[epList.currentIndex]);
        } else
            return false;
        return true;
    }

    // Plays episode e (a list entry) in place; the current one keeps playing until e's metadata arrives.
    function playEpisode(e) {
        epOpen = false;
        showOsd();
        if (!e || e.ratingKey == item.ratingKey)
            return;
        upState = 2;
        upNext = null;
        var self = page, key = String(e.ratingKey);
        epWant = key;
        Plex.metadata(key, function (err, m) {   // playback needs Media/Part/Stream, list entries lack them
            if (!self.alive || self.epWant !== key)
                return;
            self.epWant = "";
            if (err || !m) {
                console.log("metadata:", err);
                if (player.status === MediaPlayer.EndOfMedia)
                    return self.stack.pop();
                self.switchText = "Impossible de charger l'épisode.";
                self.switching = true;
                return noticeTimer.restart();
            }
            self.endSession();
            player.stop();
            errorTimer.stop();
            seekTimer.stop();
            self.seekTarget = -1;
            self.failed = false;
            self.offsetMs = parseInt(m.viewOffset) || 0;
            self.resumeMs = self.offsetMs;
            self.item = m;
            self.upState = 0;
            self.showOsd();
            self.localUrls = [];
            self.localAt = 0;
            self.cues = [];   // begin() loads the new episode's
            Plex.applyShowTracks(m, function () { if (self.alive && self.item === m) self.begin(self.offsetMs); });
        });
    }

    // cb(next episode entry or null): next in the season, else the first episode of the next season.
    function findNext(cb) {
        var self = page, it = item, go = function () {
            if (self.item !== it || self.epCur < 0)
                return cb(null);
            if (self.epCur < self.episodes.length - 1)
                return cb(self.episodes[self.epCur + 1]);
            Plex.children(it.grandparentRatingKey, function (err, seasons) {
                if (!self.alive)
                    return;
                var i = -1;
                (seasons || []).forEach(function (s, j) { if (s.ratingKey == it.parentRatingKey) i = j; });
                var s = !err && i >= 0 ? seasons[i + 1] : null;
                if (!s)
                    return cb(null);
                Plex.children(s.ratingKey, function (err2, eps) {
                    if (self.alive)
                        cb((!err2 && eps && eps[0]) || null);
                });
            });
        };
        if (epSeason === String(it.parentRatingKey) && episodes.length)
            go();
        else
            loadEpisodes(go);
    }

    function showUpNext() {
        upState = 1;
        var self = page, it = item;
        findNext(function (e) {
            if (!self.alive || self.item !== it || self.upState !== 1)
                return;
            if (!e) {
                self.upState = 2;
                if (player.status === MediaPlayer.EndOfMedia)
                    self.stack.pop();
                return;
            }
            self.upCount = 5;
            self.upNext = e;
        });
    }

    function cancelUp() {
        upState = 2;
        upNext = null;
        if (player.status === MediaPlayer.EndOfMedia)
            quit();
    }

    function ended() {
        if (canEpisodes && upState === 0)
            showUpNext();
        else if (upState !== 1 && !epWant)   // an episode picked just before the end is still loading
            stack.pop();
    }

    onPlexStateChanged: report()
    // Next-episode card: once past upAt; a seek back before it re-arms it.
    onPosMsChanged: {
        if (!canEpisodes || !p || upAt <= 0 || player.status === MediaPlayer.EndOfMedia)   // some backends rewind at the end
            return;
        if (posMs < upAt) {
            upState = 0;
            upNext = null;
        } else if (upState === 0)
            showUpNext();
    }
    onMenuTabChanged: buildMenu()
    onCuesChanged: showSub()
    onPChanged: {   // new session: drop the old one's converted part; its decision text comes when Plex answers
        var self = page, s = p;
        convertedMs = 0;
        details = "";
        if (s)
            s.decided = function () { if (self.alive && self.p === s) self.details = s.details; };
    }
    Component.onCompleted: {
        showOsd();
        var self = page;   // entry points that skip DetailPage (item menu "Reprendre") get the show's languages too
        maxKbps = Plex.savedQuality(item);   // used when Plex streams; a Freebox copy still wins (begin)
        Plex.applyShowTracks(item, function () { if (self.alive) self.begin(self.offsetMs); });
    }
    Component.onDestruction: {
        endSession();
        alive = false;
    }

    Keys.onPressed: {
        var k = event.key;
        event.accepted = true;
        if (menuOpen) {
            if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu || k === Qt.Key_Info || k === Qt.Key_Help || k === Qt.Key_T)
                menuOpen = false;
            else if ((k === Qt.Key_Left || k === Qt.Key_Right) && linked)   // a bare file has the subtitles tab only
                menuTab = (menuTab + (k === Qt.Key_Right ? 1 : 2)) % 3;
            else if (k === Qt.Key_Up)
                menuList.decrementCurrentIndex();
            else if (k === Qt.Key_Down)
                menuList.incrementCurrentIndex();
            else if (k === Qt.Key_Return || k === Qt.Key_Enter)
                applyChoice(menuList.currentIndex);
            return;
        }
        if (epOpen && epKey(k))
            return;
        if (upNext && !failed && (k === Qt.Key_Return || k === Qt.Key_Enter))
            return playEpisode(upNext);
        if (upNext && !failed && (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace))
            return cancelUp();
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_MediaStop)
            quit();
        else if (failed) {
            if (k === Qt.Key_Return || k === Qt.Key_Enter)
                retry();
        } else if (k === Qt.Key_Menu || k === Qt.Key_Info || k === Qt.Key_Help || k === Qt.Key_T)
            openMenu();
        else if (k === Qt.Key_Down && canEpisodes && osdTimer.running && !event.isAutoRepeat)
            openEpisodes();
        else if (k === Qt.Key_Up || k === Qt.Key_Down)
            showOsd();   // arrows only show the timeline: a 1 min jump there looked like random skips
        else if (k === Qt.Key_Left || k === Qt.Key_Right)
            seekBy((k === Qt.Key_Right ? 1 : -1) * holdStep(k, event.isAutoRepeat));
        else if (k === Qt.Key_AudioForward || k === Qt.Key_Forward || k === Qt.Key_MediaNext)
            seekBy(60000);
        else if (k === Qt.Key_AudioRewind || k === Qt.Key_MediaPrevious)
            seekBy(-60000);
        else if (k === Qt.Key_MediaPlay) {
            player.play();
            showOsd();
        } else if (k === Qt.Key_MediaPause) {
            player.pause();
            showOsd();
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space || k === Qt.Key_MediaTogglePlayPause)
            togglePause();
        else
            event.accepted = false;
    }

    MediaPlayer {
        id: player
        onError: {
            console.log("Player error:", error, errorString, page.p ? page.p.protocol : "");
            // one failure can post several errors: the late ones must not count against the next mode
            if (!errorTimer.running)
                errorTimer.start();
        }
        onStatusChanged: {
            if (!page.alive)
                return;
            if (status === MediaPlayer.EndOfMedia)
                page.ended();
            else
                page.applySeek();
        }
        onSeekableChanged: if (page.alive) page.applySeek()
        onPositionChanged: {
            if (!page.alive || position <= 0)
                return;
            // position() lags behind seek(): keep the target until closer to it than to the start point (5 s min: ~1 Hz reports)
            if (page.seekFrom >= 0 && Math.abs(position - page.pendingSeek) * 2 <= Math.max(10000, Math.abs(page.seekFrom - page.pendingSeek))) {
                page.pendingSeek = -1;
                page.seekFrom = -1;
            } else if (page.seekFrom >= 0 && page.seekFrom < 1000 && page.seekChecks === 0 && position > 1000) {
                page.seekStuck();   // sent while the media loaded and ignored (measured on a Freebox copy): send it again now
            }
            if (!noticeTimer.running)   // an error notice stays its 3 s
                page.switching = false;
            if (!page.latched) {
                page.addOffset = page.transcode && position < page.p.offsetMs - 5000;
                page.latched = true;
            }
            if (watchdog.running)
                watchdog.restart();
        }
    }

    VideoOutput {
        anchors.fill: parent
        source: player
        fillMode: VideoOutput.PreserveAspectFit
    }

    Text {   // app-drawn subtitles: over the video, under everything declared below (OSD, strip, card, menus)
        id: sub
        property bool atTop: false
        property int hint: 0
        visible: text !== "" && !page.failed
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width * 0.8
        y: atTop ? 40 : (osd.visible ? osd.y - 16 : parent.height - 48) - height
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
        color: "white"
        style: Text.Outline
        styleColor: "black"
        font.pixelSize: 36
        font.bold: true   // the Qt outline is 1 px: bold keeps the line readable on bright scenes
    }

    Timer { id: localWait; interval: 3000; property var cb: null; onTriggered: if (cb) cb([]) }   // begin(): disk too slow
    Timer {   // app subtitles: a few cheap lookups per second while playing, nothing per frame
        interval: 150
        repeat: true
        running: page.cues.length > 0 && player.playbackState === MediaPlayer.PlayingState
        onRunningChanged: page.showSub()   // play/pause: the right line at once
        onTriggered: page.showSub()
    }
    // No progress for 10 s while playing (not paused, not seeking) = this mode does not work here.
    Timer {
        id: watchdog
        interval: 10000
        running: page.p !== null && page.seekTarget < 0 && player.playbackState === MediaPlayer.PlayingState
        onTriggered: page.fallback()
    }
    Timer {
        interval: 10000
        repeat: true
        running: player.playbackState === MediaPlayer.PlayingState
        onTriggered: page.report()
    }
    Timer {
        interval: 30000
        repeat: true
        running: page.plexState === "paused" && page.transcode
        onTriggered: if (page.alive && page.p) Plex.pingTranscode(page.p.session)
    }
    Timer {
        id: errorTimer
        interval: 400
        onTriggered: page.fallback()
    }
    Timer {
        id: noticeTimer
        interval: 3000
        onTriggered: page.switching = false
    }
    Timer {
        id: seekTimer
        interval: 700
        onTriggered: page.commitSeek()
    }
    Timer {
        id: seekCheck
        interval: 4000
        onTriggered: page.seekStuck()
    }
    Timer {
        id: osdTimer
        interval: 4000
    }
    Timer {   // converted part of a transcode: one small LAN request every 3 s, only while the timeline shows
        interval: 3000
        repeat: true
        triggeredOnStart: true
        running: osd.visible && page.transcode
        onTriggered: {
            var self = page, s = page.p;
            Plex.transcodeConverted(s.session, s.offsetMs, page.durationMs, function (err, ms) {
                if (!err && self.alive && self.p === s)
                    self.convertedMs = ms;
            });
        }
    }
    Timer {   // next-episode countdown
        interval: 1000
        repeat: true
        running: page.alive && page.upNext !== null && !page.menuOpen && !page.epOpen && !subSearch.visible && !page.failed
            && player.playbackState !== MediaPlayer.PausedState
        onTriggered: if (--page.upCount <= 0) page.playEpisode(page.upNext)
    }

    Rectangle {
        anchors.centerIn: parent
        width: waitText.width + 60
        height: 80
        radius: 8
        color: "#B0000000"
        visible: !page.failed && (page.switching || page.buffering)
        Text {
            id: waitText
            anchors.centerIn: parent
            color: "white"
            font.pixelSize: 26
            text: page.switching ? page.switchText : "Chargement…"
        }
    }

    Rectangle {
        id: osd
        anchors { left: parent.left; right: parent.right; bottom: page.epOpen ? strip.top : parent.bottom }
        height: 160
        color: "#B0000000"
        visible: (osdTimer.running || page.epOpen) && !page.failed

        Text {
            anchors { left: parent.left; right: mode.left; top: parent.top; margins: 40; topMargin: 24 }
            color: "white"
            font.pixelSize: 30
            font.bold: true
            elide: Text.ElideRight
            textFormat: Text.PlainText   // titles come from the server or file names: no rich text (<img> fetches URLs)
            text: !page.item ? "" : (page.item.grandparentTitle ? page.item.grandparentTitle + " · " : "") + (page.item.title || "")
        }
        Column {
            id: mode
            anchors { right: parent.right; top: parent.top; margins: 40; topMargin: 26 }
            Text {
                anchors.right: parent.right
                color: "#E5A00D"
                font.pixelSize: 24
                text: !page.p ? "" : page.local ? "Fichier local" : !page.transcode ? "Direct" : "Transcodage"
            }
            Text {   // transcode: the quality chosen in the menu, then what Plex does with the video and audio; Freebox copy: its content
                visible: page.transcode || page.local
                anchors.right: parent.right
                color: "#B0B0B8"
                font.pixelSize: 16
                textFormat: Text.PlainText
                text: page.local ? page.localInfo
                    : (page.qualities.filter(function (q) { return q.id === page.maxKbps; })[0] || page.qualities[0]).label
                    + (page.details ? " · " + page.details : "")
            }
        }
        Rectangle {
            id: bar
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 40; topMargin: 82 }
            height: 8
            radius: 4
            color: "#555555"
            Rectangle {   // loaded: converted ahead by Plex (transcode), the whole file (Freebox copy); unknown for Plex direct play
                height: parent.height
                radius: 4
                color: "#A8A8B0"
                width: page.local ? parent.width
                    : page.durationMs > 0 ? parent.width * Math.min(1, page.convertedMs / page.durationMs) : 0
            }
            Rectangle {
                height: parent.height
                radius: 4
                color: "#E5A00D"
                width: page.durationMs > 0 ? parent.width * Math.min(1, page.shownMs / page.durationMs) : 0
            }
        }
        Text {
            anchors { left: parent.left; top: bar.bottom; leftMargin: 40; topMargin: 14 }
            color: "white"
            font.pixelSize: 24
            text: page.fmt(page.shownMs) + " / " + page.fmt(page.durationMs)
                + (player.playbackState === MediaPlayer.PausedState ? "   Pause" : "")
        }
        KeyHint {
            visible: !page.local || page.linked || page.localSubs.length > 0
            anchors { right: parent.right; top: bar.bottom; rightMargin: 40; topMargin: 16 }
            keys: [{ key: "green", text: page.linked || !page.local ? "audio, sous-titres, qualité" : "sous-titres" }]
        }
        Image {   // Down = episode strip
            visible: page.canEpisodes && !page.epOpen
            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 10 }
            source: "../images/chevron.png"
            smooth: false
        }
    }

    Rectangle {
        id: strip
        visible: page.epOpen
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 296 + seasonList.height + seasonList.anchors.topMargin
        color: "#1A1A20"
        Item {
            id: epBtns
            x: 40
            y: 20
            width: parent.width - 80
            height: 44
            Repeater {
                model: page.epButtons
                Rectangle {
                    readonly property bool sel: page.epRow === 0 && index === page.epBtn
                    x: modelData.idx > page.epCur ? epBtns.width - width : 0   // previous on the left, next on the right
                    width: btnText.width + 40
                    height: 44
                    radius: 6
                    color: sel ? "#E5A00D" : "#2E2E36"
                    Text {
                        id: btnText
                        anchors.centerIn: parent
                        text: modelData.text
                        font.pixelSize: 22
                        color: parent.sel ? "black" : "white"
                    }
                }
            }
        }
        KeyHint {
            anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: epBtns.verticalCenter }
            keys: [{ key: "ok", text: "lire" }, { key: "back", text: "fermer" }]
        }
        ListView {   // seasons: Left/Right shows another season's episodes in the tiles below
            id: seasonList
            visible: page.seasons.length > 1
            anchors { left: parent.left; right: parent.right; top: epBtns.bottom; leftMargin: 40; rightMargin: 40; topMargin: visible ? 16 : 0 }
            height: visible ? 40 : 0
            orientation: ListView.Horizontal
            spacing: 12
            clip: true
            interactive: false
            model: page.seasons
            delegate: Rectangle {
                readonly property bool shown: index === page.seasonIdx
                readonly property bool sel: shown && page.epRow === 2
                width: seasonText.width + 32
                height: 40
                radius: 6
                color: sel ? "#E5A00D" : shown ? "#4A4A54" : "#2E2E36"
                Text {
                    id: seasonText
                    anchors.centerIn: parent
                    text: modelData.title || ("Saison " + modelData.index)
                    textFormat: Text.PlainText
                    font.pixelSize: 20
                    color: parent.sel ? "black" : parent.shown ? "white" : "#b4b4bc"
                }
            }
        }
        ListView {
            id: epList
            anchors { left: parent.left; right: parent.right; top: seasonList.bottom; leftMargin: 40; rightMargin: 40; topMargin: 20 }
            height: 126 + 64   // tile + 2-line title below it
            orientation: ListView.Horizontal
            spacing: 20
            clip: true
            interactive: false
            focus: page.epOpen && page.epRow === 1   // the current Poster draws its focus frame
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            model: page.episodes
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
            delegate: Poster {
                width: 224
                height: 126
                thumb: modelData.thumb || ""
                title: ""   // Poster's own title is one elided line: 2 lines drawn below instead
                progress: +modelData.viewOffset && +modelData.duration ? modelData.viewOffset / modelData.duration : 0
                watched: +modelData.viewCount > 0 && !(+modelData.viewOffset > 0)
                downloaded: !!Plex.downloadPath(modelData.ratingKey)
                downloading: Plex.downloadBusy(modelData.ratingKey)
                Rectangle {   // current episode
                    visible: modelData.ratingKey == page.item.ratingKey
                    x: 6
                    y: 6
                    width: nowText.width + 16
                    height: 26
                    radius: 4
                    color: "#E5A00D"
                    Text {
                        id: nowText
                        anchors.centerIn: parent
                        text: "En cours"
                        color: "black"
                        font.pixelSize: 16
                        font.bold: true
                    }
                }
                Text {
                    y: parent.height + 6
                    width: parent.width
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    color: parent.activeFocus ? "white" : "#b4b4bc"
                    font.pixelSize: 22
                    text: (modelData.index ? modelData.index + ". " : "") + (modelData.title || "")
                }
            }
        }
        Text {
            visible: page.episodes.length === 0
            anchors.centerIn: epList
            color: "#B0B0B8"
            font.pixelSize: 24
            text: page.epSeason ? "Chargement…" : "Impossible de charger les épisodes."
        }
    }

    Rectangle {   // next-episode card
        visible: page.upNext !== null && !page.epOpen && !page.menuOpen && !page.failed
        anchors { right: parent.right; bottom: osd.visible ? osd.top : parent.bottom; margins: 30 }
        width: 460
        height: upCol.height + 40
        radius: 8
        color: "#1A1A20"
        Column {
            id: upCol
            x: 20
            y: 20
            width: parent.width - 40
            spacing: 10
            Text {
                width: parent.width
                elide: Text.ElideRight
                textFormat: Text.PlainText
                color: "white"
                font.pixelSize: 24
                font.bold: true
                text: page.upNext ? "Épisode suivant : " + page.epLabel(page.upNext) : ""
            }
            Text {
                color: "#E5A00D"
                font.pixelSize: 22
                text: "dans " + page.upCount + " s"
            }
            KeyHint {
                keys: [{ key: "ok", text: "lire maintenant" }, { key: "back", text: "annuler" }]
            }
        }
    }

    Rectangle {
        anchors.centerIn: parent
        width: 760
        height: 200
        radius: 8
        color: "#E0101014"
        visible: page.failed
        Column {
            anchors.centerIn: parent
            spacing: 24
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "white"
                font.pixelSize: 30
                text: "Impossible de lire cette vidéo."
            }
            KeyHint {
                anchors.horizontalCenter: parent.horizontalCenter
                keys: [{ key: "ok", text: "réessayer" }, { key: "back", text: "quitter" }]
            }
        }
    }

    Rectangle {
        visible: page.menuOpen
        anchors { right: parent.right; top: parent.top; bottom: parent.bottom }
        width: 460
        color: "#1A1A20"
        Row {
            id: tabs
            anchors { left: parent.left; top: parent.top; margins: 28 }
            spacing: 28
            Repeater {
                model: page.linked ? ["Audio", "Sous-titres", "Qualité"] : ["Sous-titres"]
                Text {
                    property bool on: index === page.menuTab || !page.linked
                    text: modelData
                    font.pixelSize: 26
                    font.bold: on
                    color: on ? "#E5A00D" : "#B0B0B8"
                }
            }
        }
        ListView {
            id: menuList
            anchors { left: parent.left; right: parent.right; top: tabs.bottom; bottom: menuHint.top; margins: 28 }
            model: page.menuModel
            interactive: false
            clip: true
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
            delegate: Rectangle {
                id: row
                width: menuList.width
                height: 56
                color: row.ListView.isCurrentItem ? "#E5A00D" : "#1A1A20"
                Tick {   // the track or quality in use
                    visible: modelData.current === true
                    anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
                }
                Text {
                    x: 16
                    width: parent.width - (modelData.current === true ? 72 : 32)
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText   // track names come from the file's tags
                    font.pixelSize: 24
                    font.bold: modelData.current === true
                    color: row.ListView.isCurrentItem ? "black" : modelData.current === true ? "#E5A00D" : "white"
                    text: modelData.label
                }
            }
        }
        KeyHint {
            id: menuHint
            anchors { left: parent.left; bottom: parent.bottom; margins: 28 }
            spacing: 16
            keys: [{ key: "leftright", text: "onglet" }, { key: "ok", text: "choisir" }, { key: "back", text: "fermer" }]
        }
    }

    // Online subtitle search from the subtitles menu; the downloaded subtitle is already selected on the server.
    SubtitleSearch {
        id: subSearch
        anchors.fill: parent
        onDone: {
            var found = item, cur = page.part();   // signal argument "item" = reloaded metadata
            var np = Plex.firstPart(found) || {};
            var burnt = page.burnedIn();
            cur.Stream = np.Stream || cur.Stream;
            var sel = (cur.Stream || []).filter(function (s) { return s.streamType == 3 && s.selected; })[0];
            page.switchText = "Changement de piste…";
            page.switching = true;
            page.subtitleChanged(sel ? sel.id : 0, burnt, page.posMs);
        }
    }
}
