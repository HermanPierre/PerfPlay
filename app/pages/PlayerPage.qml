import QtQuick 2.7
import QtMultimedia 5.5
import "../components"
import "../plex/Plex.js" as Plex

FocusScope {
    id: page
    anchors.fill: parent

    property var stack
    property bool videoPage: true
    property var item
    property real offsetMs: 0

    property bool alive: true
    property var p: null            // current Plex.playback() result, null when no session
    property bool failed: false
    property bool switching: false
    property real resumeMs: 0       // absolute position kept when the session ends (error screen, retry)
    property real pendingSeek: -1   // direct play: target shown/reported until the position gets near it
    property real seekFrom: -1      // position when that seek was sent, -1 = not sent yet (media not seekable)
    property real seekTarget: -1    // user seek waiting for the 700 ms debounce
    property bool latched: false    // transcode: offset rule decided on the first progress
    property bool addOffset: false
    property int maxKbps: 0         // chosen quality cap, 0 = original
    property bool menuOpen: false
    property int menuTab: 0         // 0 audio, 1 subtitles, 2 quality
    property var menuModel: []
    property string switchText: ""
    property real holdStart: 0
    property real lastKey: 0
    property int lastKeyCode: 0
    property int rev: 0             // bumped when item stream flags change (bindings do not see nested changes)
    readonly property var qualities: [
        { id: 0, label: "Originale" }, { id: 20000, label: "20 Mb/s · 1080p" }, { id: 12000, label: "12 Mb/s · 1080p" },
        { id: 8000, label: "8 Mb/s · 1080p" }, { id: 4000, label: "4 Mb/s · 720p" }, { id: 2000, label: "2 Mb/s · 720p" }]

    readonly property bool transcode: p !== null && p.protocol !== "direct"
    readonly property bool buffering: player.status === MediaPlayer.Loading
        || player.status === MediaPlayer.Buffering || player.status === MediaPlayer.Stalled
    readonly property real durationMs: (item && Number(item.duration)) || player.duration
    // Absolute ms in the item (transcode positions may restart at 0 after an offset).
    readonly property real posMs: !p ? resumeMs
        : !transcode ? (pendingSeek >= 0 ? pendingSeek : player.position)
        : !latched ? p.offsetMs
        : player.position + (addOffset ? p.offsetMs : 0)
    readonly property real shownMs: seekTarget >= 0 ? seekTarget : posMs
    readonly property string plexState: !p ? ""
        : player.playbackState === MediaPlayer.PausedState ? "paused"
        : player.playbackState !== MediaPlayer.PlayingState ? ""
        : buffering ? "buffering" : "playing"
    readonly property bool burn: {
        rev;
        var part = ((((item && item.Media) || [])[0] || {}).Part || [])[0] || {};
        return (part.Stream || []).some(function (s) { return s.streamType == 3 && s.selected; });
    }

    function start(ms, protocol) {
        if (!alive)
            return;
        if (transcode)
            Plex.stopTranscode(p.session);
        // HLS fails on the real box (measured), so transcodes start with progressive http
        var r = Plex.playback(item, { offsetMs: ms, maxVideoBitrate: maxKbps,
            protocol: protocol || (!maxKbps && Plex.canDirectPlay(item) ? "direct" : "http") });
        p = r && r.url ? r : null;
        if (!p) {
            resumeMs = ms;
            return fail();
        }
        latched = false;
        seekFrom = -1;
        pendingSeek = transcode || ms <= 0 ? -1 : ms;
        player.source = p.url;
        player.play();
    }

    // timeline "stopped" + stopTranscode, keeps the position for a retry.
    function endSession() {
        if (!p)
            return;
        resumeMs = posMs;
        Plex.timeline(item, "stopped", Math.round(resumeMs), p.session);
        if (transcode)
            Plex.stopTranscode(p.session);
        p = null;
    }

    function fail() {
        endSession();
        player.source = "";
        switching = false;
        failed = true;
    }

    // direct -> http -> hls -> error; always forward, so each step runs at most once per chain.
    function fallback() {
        if (!alive || !p || failed)
            return;
        var order = ["direct", "http", "hls"], from = p.protocol, i = order.indexOf(from);
        if (from === "hls")
            Plex.markHlsBroken();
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
        return ((((item && item.Media) || [])[0] || {}).Part || [])[0] || {};
    }

    function buildMenu() {
        var list, cur = 0;
        if (menuTab === 2) {
            list = qualities.map(function (q) { return { id: q.id, label: q.label }; });
            cur = maxKbps;
        } else {
            var type = menuTab === 0 ? 2 : 3;
            var st = (part().Stream || []).filter(function (s) { return s.streamType == type; });
            var sel = st.filter(function (s) { return s.selected; })[0] || (type === 2 ? st[0] : null);
            list = st.map(function (s) {
                return { id: s.id, label: s.extendedDisplayTitle || s.displayTitle || s.language || ("Piste " + s.id) };
            });
            if (type === 3)
                list.unshift({ id: 0, label: "Aucun" });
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
        menuTab = 0;
        buildMenu();
        menuOpen = true;
    }

    // Audio/subtitles: the server applies the choice (the box cannot switch tracks), then playback restarts here.
    function applyChoice(i) {
        var e = menuModel[i], tab = menuTab, at = posMs;
        menuOpen = false;
        if (!e || e.current || !p)
            return;
        switchText = "Changement de piste…";
        switching = true;
        if (tab === 2) {
            maxKbps = e.id;
            return start(at);
        }
        var type = tab === 0 ? 2 : 3, pt = part();
        Plex.selectStreams(pt.id, type === 2 ? e.id : undefined, type === 3 ? e.id : undefined, function (err) {
            if (!alive)
                return;
            if (err) {
                console.log("selectStreams:", err);
                switchText = "Impossible de changer de piste.";
                return noticeTimer.restart();
            }
            (pt.Stream || []).forEach(function (s) {
                if (s.streamType == type)
                    s.selected = s.id == e.id;
            });
            Plex.rememberTracks(item);
            rev++;
            start(at);
        });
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
            Plex.timeline(item, plexState, Math.round(posMs), p.session);
    }

    function applySeek() {
        if (pendingSeek >= 0 && seekFrom < 0 && player.seekable) {
            seekFrom = player.position;
            player.seek(pendingSeek);
        }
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
        if (!alive || !p || seekTarget < 0)
            return;
        var t = seekTarget;
        seekTarget = -1;
        if (transcode) {
            start(t, p.protocol);
        } else {
            pendingSeek = t;
            seekFrom = -1;
            applySeek();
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

    onPlexStateChanged: report()
    onMenuTabChanged: buildMenu()
    Component.onCompleted: {
        showOsd();
        var self = page;   // entry points that skip DetailPage (item menu "Reprendre") get the show's languages too
        Plex.applyShowTracks(item, function () { if (self.alive) self.start(self.offsetMs); });
    }
    Component.onDestruction: {
        endSession();
        alive = false;
    }

    Keys.onPressed: {
        var k = event.key;
        event.accepted = true;
        if (menuOpen) {
            if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu || k === Qt.Key_Info || k === Qt.Key_T)
                menuOpen = false;
            else if (k === Qt.Key_Left)
                menuTab = (menuTab + 2) % 3;
            else if (k === Qt.Key_Right)
                menuTab = (menuTab + 1) % 3;
            else if (k === Qt.Key_Up)
                menuList.decrementCurrentIndex();
            else if (k === Qt.Key_Down)
                menuList.incrementCurrentIndex();
            else if (k === Qt.Key_Return || k === Qt.Key_Enter)
                applyChoice(menuList.currentIndex);
            return;
        }
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_MediaStop)
            quit();
        else if (failed) {
            if (k === Qt.Key_Return || k === Qt.Key_Enter)
                retry();
        } else if (k === Qt.Key_Menu || k === Qt.Key_Info || k === Qt.Key_T)
            openMenu();
        else if (k === Qt.Key_Left || k === Qt.Key_Right)
            seekBy((k === Qt.Key_Right ? 1 : -1) * holdStep(k, event.isAutoRepeat));
        else if (k === Qt.Key_Up || k === Qt.Key_AudioForward || k === Qt.Key_Forward || k === Qt.Key_MediaNext)
            seekBy(60000);
        else if (k === Qt.Key_Down || k === Qt.Key_AudioRewind || k === Qt.Key_MediaPrevious)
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
                page.stack.pop();
            else
                page.applySeek();
        }
        onSeekableChanged: if (page.alive) page.applySeek()
        onPositionChanged: {
            if (!page.alive || position <= 0)
                return;
            // position() lags behind seek(): keep the target until we are closer to it than to the start point
            if (page.seekFrom >= 0 && Math.abs(position - page.pendingSeek) * 2 <= Math.abs(page.seekFrom - page.pendingSeek)) {
                page.pendingSeek = -1;
                page.seekFrom = -1;
            }
            page.switching = false;
            if (page.transcode && !page.latched) {
                page.addOffset = position < page.p.offsetMs - 5000;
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
        id: osdTimer
        interval: 4000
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
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 160
        color: "#B0000000"
        visible: osdTimer.running && !page.failed

        Text {
            anchors { left: parent.left; right: modeText.left; top: parent.top; margins: 40; topMargin: 24 }
            color: "white"
            font.pixelSize: 30
            font.bold: true
            elide: Text.ElideRight
            text: !page.item ? "" : (page.item.grandparentTitle ? page.item.grandparentTitle + " · " : "") + (page.item.title || "")
        }
        Text {
            id: modeText
            anchors { right: parent.right; top: parent.top; margins: 40; topMargin: 28 }
            color: "#E5A00D"
            font.pixelSize: 24
            text: !page.p ? "" : !page.transcode ? "Direct" : page.burn ? "Sous-titres incrustés" : "Transcodage"
        }
        Rectangle {
            id: bar
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 40; topMargin: 82 }
            height: 8
            radius: 4
            color: "#555555"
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
            anchors { right: parent.right; top: bar.bottom; rightMargin: 40; topMargin: 16 }
            keys: [{ key: "green", text: "audio, sous-titres, qualité" }]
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
                model: ["Audio", "Sous-titres", "Qualité"]
                Text {
                    text: modelData
                    font.pixelSize: 26
                    font.bold: index === page.menuTab
                    color: index === page.menuTab ? "#E5A00D" : "#B0B0B8"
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
                Text {
                    x: 16
                    width: parent.width - 32
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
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
}
