import QtQuick 2.7
import QtMultimedia 5.5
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
        var part = ((((item && item.Media) || [])[0] || {}).Part || [])[0] || {};
        return (part.Stream || []).some(function (s) { return s.streamType == 3 && s.selected; });
    }

    function start(ms, protocol) {
        if (!alive)
            return;
        if (transcode)
            Plex.stopTranscode(p.session);
        var r = Plex.playback(item, protocol ? { offsetMs: ms, protocol: protocol } : { offsetMs: ms });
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

    // direct -> hls -> http -> error; always forward, so each step runs at most once per chain.
    function fallback() {
        if (!alive || !p || failed)
            return;
        var order = ["direct", "hls", "http"];
        var i = order.indexOf(p.protocol);
        if (p.protocol === "hls")
            Plex.markHlsBroken();
        if (i < 0 || i === order.length - 1)
            return fail();
        switching = true;
        // Plex.js may answer "http" for "hls" once hls is known broken; p.protocol is the truth.
        start(posMs, order[i + 1]);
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
    Component.onCompleted: {
        showOsd();
        start(offsetMs);
    }
    Component.onDestruction: {
        endSession();
        alive = false;
    }

    Keys.onPressed: {
        var k = event.key;
        event.accepted = true;
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_MediaStop)
            quit();
        else if (failed) {
            if (k === Qt.Key_Return || k === Qt.Key_Enter)
                retry();
        } else if (k === Qt.Key_Left)
            seekBy(-10000);
        else if (k === Qt.Key_Right)
            seekBy(10000);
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
        onError: page.fallback()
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
            text: page.switching ? "Changement de mode de lecture…" : "Chargement…"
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
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#E5A00D"
                font.pixelSize: 26
                text: "OK = réessayer, Retour = quitter"
            }
        }
    }
}
