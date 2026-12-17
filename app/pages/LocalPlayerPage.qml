import QtQuick 2.7
import QtMultimedia 5.5
import "../components"

// Plays an offline copy from the Freebox Server disk: plain URL, no Plex session, tracks or quality.
// urls are tried in order (share link public URL, then LAN variants); the first that plays wins.
FocusScope {
    id: page
    property var stack
    property bool videoPage: true
    property var urls: []
    property string title
    property int at: 0
    property bool alive: true
    property bool logged: false

    anchors.fill: parent
    focus: true
    Component.onDestruction: alive = false

    function clock(ms) {
        var s = Math.floor(ms / 1000), m = Math.floor(s / 60) % 60, r = s % 60;
        return Math.floor(s / 3600) + ":" + (m < 10 ? "0" : "") + m + ":" + (r < 10 ? "0" : "") + r;
    }
    function osd() { osdTimer.restart(); }

    MediaPlayer {
        id: player
        autoPlay: true
        source: page.urls[page.at] || ""
        onError: errorTimer.restart()   // debounced like PlayerPage: one failure can raise several errors
        onStatusChanged: if (!page.logged && (status === MediaPlayer.Buffered || status === MediaPlayer.Loaded)) {
            page.logged = true;
            console.log("LocalPlayer: playing candidate", page.at);
        }
    }
    Timer {
        id: errorTimer
        interval: 400
        onTriggered: {
            console.log("LocalPlayer: candidate", page.at, "failed:", player.errorString);
            if (page.at + 1 < page.urls.length) page.at++;
            else message.text = "Lecture impossible.\n" + player.errorString;
        }
    }
    Timer { id: osdTimer; interval: 4000; running: true }

    VideoOutput {
        anchors.fill: parent
        source: player
        fillMode: VideoOutput.PreserveAspectFit
    }

    Rectangle {
        visible: osdTimer.running || player.playbackState !== MediaPlayer.PlayingState
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 110
        color: "#CC101014"
        Text {
            x: 40; y: 18; width: parent.width - 80
            text: page.title + (player.playbackState === MediaPlayer.PausedState ? "   Pause" : "")
            color: "white"; font.pixelSize: 26; font.bold: true; elide: Text.ElideRight
        }
        Text {
            x: 40; y: 62
            text: clock(player.position) + " / " + clock(player.duration)
            color: "#b4b4bc"; font.pixelSize: 22
        }
        KeyHint {
            anchors { right: parent.right; rightMargin: 40; verticalCenter: parent.verticalCenter }
            keys: [{ key: "ok", text: "pause" }, { key: "leftright", text: "avancer / reculer" }, { key: "back", text: "quitter" }]
        }
    }

    Text {
        id: message
        anchors.centerIn: parent
        color: "white"; font.pixelSize: 26
        horizontalAlignment: Text.AlignHCenter
    }

    Keys.onPressed: {
        var k = event.key;
        if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space || k === Qt.Key_MediaTogglePlayPause) {
            if (player.playbackState === MediaPlayer.PlayingState) player.pause(); else player.play();
        } else if (k === Qt.Key_Left || k === Qt.Key_Right) {
            var step = event.isAutoRepeat ? 60000 : 10000;   // held: one minute per repeat
            player.seek(Math.max(0, Math.min(player.duration, player.position + (k === Qt.Key_Left ? -step : step))));
        } else if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace) {
            player.stop();
            stack.pop();
        } else {
            return;
        }
        osd();
        event.accepted = true;
    }
}
