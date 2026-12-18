import QtQuick 2.7
import QtQuick.Window 2.2
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef

// Green-key actions on a movie, episode, show or season (contract v1.3). Hidden until open().
Item {
    id: root

    property var stack
    property bool showInfo: true
    signal changed(string ratingKey, string action)

    property bool alive: true
    property var entry: ({})
    property var actions: []
    property Item prev: null        // typed Item: becomes null if that delegate is destroyed meanwhile
    property Item prevHost: null    // the page's child holding prev (its grid or row list): outlives a model rebuild
    property string message: ""
    property bool busy: false
    property int dlAt: -1           // index of the Freebox download line, -1 when there is none
    property string dlState: ""     // Disk.status(): "", "ready", "NN %", "error"
    property real dlBytes: 0
    property int gen: 0             // bumped on open/close: late answers of a closed menu are dropped

    visible: false
    Component.onDestruction: alive = false

    function hms(ms) {
        var s = Math.floor(ms / 1000), m = Math.floor(s / 60) % 60, r = s % 60;
        return Math.floor(s / 3600) + ":" + (m < 10 ? "0" : "") + m + ":" + (r < 10 ? "0" : "") + r;
    }

    function mediaBytes(m) {
        var part = ((((m && m.Media) || [])[0] || {}).Part || [])[0] || {};
        return Number(part.size) || 0;
    }

    function open(e, extra) {
        dlAt = -1;
        dlState = "";
        var a = [], off = Number(e.viewOffset) || 0, seen = Number(e.viewCount) > 0;
        var leaves = Number(e.leafCount) || 0, viewed = Number(e.viewedLeafCount) || 0;
        if (e.type === "movie" || e.type === "episode") {
            a.push(off > 0 ? { label: "Reprendre à " + hms(off), run: function () { play(off); } }
                           : { label: "Lire", run: function () { play(0); } });
            if (off > 0) a.push({ label: "Lire depuis le début", run: function () { play(0); } });
            if (!seen || off > 0) a.push({ label: "Marquer comme vu", run: function () { act("markWatched"); } });
            if (seen || off > 0) a.push({ label: "Marquer comme non vu", run: function () { act("markUnwatched"); } });
            if (off > 0 || e.inContinue)
                a.push({ label: "Retirer de « Reprendre »", run: function () { act("removeFromContinue"); } });
            if (e.type === "episode" && e.grandparentRatingKey)
                a.push({ label: "Aller à la série", run: function () { go("pages/ShowPage.qml", e.grandparentRatingKey); } });
            if (showInfo) a.push({ label: "Infos", run: function () { go("pages/DetailPage.qml", e.ratingKey); } });
            if (DiskRef.get() && DiskRef.get().available) {
                dlBytes = mediaBytes(e);
                dlState = Plex.downloadPath(e.ratingKey) ? "ready" : "";
                dlAt = a.length;
                a.push({ label: DiskRef.get().label(dlState, dlBytes), run: download });
            }
        } else {
            a.push({ label: "Ouvrir", run: openShow });
            if (viewed < leaves) a.push({ label: "Marquer comme vu", run: function () { act("markWatched"); } });
            if (viewed > 0) a.push({ label: "Marquer comme non vu", run: function () { act("markUnwatched"); } });
        }
        a.push({ label: "Actualiser les métadonnées", run: function () { act("refreshMetadata"); } });
        (extra || []).forEach(function (x) {
            a.push({ label: x.label, run: function () { close(); x.run(); } });
        });
        entry = e;
        actions = a;
        message = "";
        busy = false;
        gen++;
        prev = Window.activeFocusItem;
        prevHost = prev;
        while (prevHost && prevHost.parent !== root.parent) prevHost = prevHost.parent;
        visible = true;
        list.currentIndex = 0;
        list.forceActiveFocus();
        if (dlAt >= 0 && dlState) refreshDl();
        else if (dlAt >= 0 && !dlBytes) sizeLater(e.ratingKey);
    }

    // Home rows carry no file size: fetch it once the menu is up, then add it to the download label.
    function sizeLater(key) {
        var self = root, g = gen;
        Plex.metadata(key, function (err, m) {
            if (!self.alive || g !== self.gen || err || !self.mediaBytes(m)) return;
            self.dlBytes = self.mediaBytes(m);
            self.setDl(self.dlState);
        });
    }

    // Download line in place (keeps the selection): state from the disk, progress refreshed by dlTimer.
    function setDl(state) {
        dlState = state;
        var a = actions.slice(), i = list.currentIndex;
        a[dlAt] = { label: DiskRef.get().label(state, dlBytes), run: a[dlAt].run };
        actions = a;
        list.currentIndex = i;
    }
    function refreshDl() {
        var self = root, g = gen;
        DiskRef.get().status(entry.ratingKey, function (st) { if (self.alive && g === self.gen) self.setDl(st); });
    }

    function close() {
        gen++;
        busy = false;
        visible = false;
        // Not parent.forceActiveFocus(): the page's focus child is this menu, so focus would come back here, hidden.
        if (prev) prev.forceActiveFocus();
        else if (prevHost) prevHost.forceActiveFocus();
        prev = null;
        prevHost = null;
    }

    // Close before pushing (also for extras): close() refocusing the old item would steal focus from the new page.
    function go(url, key) {
        close();
        stack.push(url, { ratingKey: key });
    }

    // Runs fn(err, result) only if the menu is still alive and open for the same request.
    function guarded(fn) {
        var self = root, g = gen;
        busy = true;
        message = "Chargement…";
        return function (err, res) {
            if (!self.alive || g !== self.gen) return;
            self.busy = false;
            self.message = err ? String(err) : "";
            if (!err) fn(res);
        };
    }

    function play(offsetMs) {
        Plex.metadata(entry.ratingKey, guarded(function (m) {
            close();
            stack.push("pages/PlayerPage.qml", { item: m, offsetMs: offsetMs });
        }));
    }

    // Offline copy on the Freebox Server disk; the menu stays open and shows the progress. Once asked, the line
    // leads to Téléchargements (progress, delete) instead of downloading again.
    function download() {
        if (dlState) {
            close();
            return stack.push("pages/DownloadsPage.qml");
        }
        Plex.metadata(entry.ratingKey, guarded(function (m) {
            DiskRef.get().download(m, guarded(function () { setDl("0 %"); }));
        }));
    }

    // Season: ShowPage needs the show's key; fetch it when the page did not map it.
    function openShow() {
        var e = entry, k = e.type === "season" ? e.parentRatingKey || e.grandparentRatingKey : e.ratingKey;
        if (k) return go("pages/ShowPage.qml", k);
        Plex.metadata(e.ratingKey, guarded(function (m) { go("pages/ShowPage.qml", m.parentRatingKey); }));
    }

    // action = name of the Plex.js function, also passed as-is in changed().
    function act(action) {
        var key = String(entry.ratingKey);
        Plex[action](key, guarded(function () {
            changed(key, action);
            close();
        }));
    }

    // Swallows every key while open so nothing reaches the page (Back must not pop it).
    Keys.onPressed: {
        var k = event.key;
        event.accepted = true;
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu || k === Qt.Key_M)
            close();
        else if ((k === Qt.Key_Return || k === Qt.Key_Enter) && !busy && list.currentIndex >= 0)
            actions[list.currentIndex].run();
    }

    Timer {
        id: dlTimer
        interval: 2000
        repeat: true
        running: root.visible && root.dlAt >= 0 && /%$/.test(root.dlState)
        onTriggered: root.refreshDl()
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(640, root.width - 80)
        height: list.height + (root.message !== "" ? 134 : 98)   // the message line only takes room when there is one
        radius: 8
        color: "#202026"
        border.color: "#E5A00D"
        border.width: 2

        Text {
            x: 30; y: 22; width: parent.width - 60
            text: root.entry.title || ""
            color: "white"; font.pixelSize: 28; font.bold: true
            elide: Text.ElideRight
        }

        ListView {
            id: list
            x: 20; y: 78; width: parent.width - 40
            height: Math.min(count * 54 - 6, root.height - 174)
            clip: count * 54 - 6 > height
            spacing: 6
            model: root.actions
            keyNavigationEnabled: true
            boundsBehavior: Flickable.StopAtBounds
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            delegate: Rectangle {
                property bool hot: ListView.isCurrentItem && ListView.view.activeFocus
                width: ListView.view.width; height: 48; radius: 6
                color: hot ? "#E5A00D" : "#3A3A40"
                Text {
                    x: 20; width: parent.width - 40; anchors.verticalCenter: parent.verticalCenter
                    text: modelData.label; font.pixelSize: 24; elide: Text.ElideRight
                    color: parent.hot ? "#101014" : "white"
                }
                Tick {   // the copy is on the Freebox
                    color: "#1F6FD6"
                    icon: "../images/download.png"
                    visible: index === root.dlAt && root.dlState === "ready"
                    anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                }
            }
        }

        Text {
            x: 30; y: parent.height - 44; width: parent.width - 60
            text: root.message
            color: root.busy ? "#b4b4bc" : "#FF5A5A"; font.pixelSize: 22
            elide: Text.ElideRight
        }
    }
}
