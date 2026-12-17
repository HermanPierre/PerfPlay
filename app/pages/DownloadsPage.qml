import QtQuick 2.7
import "../components"
import "../plex/DiskRef.js" as DiskRef
import "../plex/Plex.js" as Plex

// Offline copies on the Freebox Server disk (app/plex/Disk.qml). Refreshes while something downloads.
FocusScope {
    id: page
    property var stack
    property bool alive: true
    property string message: "Chargement…"
    property bool downloading: false
    property string space: ""
    property var confirm: null      // item waiting for "OK = supprimer"

    anchors.fill: parent
    Component.onCompleted: load()
    Component.onDestruction: alive = false
    function activated() { load(); }

    function load() {
        var self = page, disk = DiskRef.get();
        if (!disk) { message = "Disque Freebox indisponible"; return; }
        disk.space(function (err, free, total) {
            if (self.alive && !err) self.space = "Espace libre sur la Freebox : " + disk.sizeText(free) + " sur " + disk.sizeText(total);
        });
        disk.list(function (err, items) {
            if (!self.alive) return;
            if (err) { self.message = "Erreur : " + err + "\nOK = réessayer"; return; }
            var i = list.currentIndex;
            rows.clear();
            items.forEach(function (x) { rows.append(x); });
            list.currentIndex = Math.min(Math.max(i, 0), rows.count - 1);
            self.downloading = items.some(function (x) { return x.info !== "" && x.info.indexOf("Erreur") !== 0; });
            self.message = items.length ? "" : "Aucun téléchargement.\nTouche verte sur un film ou un épisode : « Télécharger sur la Freebox ».";
            list.forceActiveFocus();
        });
    }

    // A copy linked to its Plex item plays with the item's metadata (episode strip, next episode, progress sent to Plex);
    // without it (old folder, other server, no internet) it plays as a bare file.
    function play(x) {
        var self = page, name = x.name, rk = x.ratingKey;   // x is a model row: the 5 s refresh may replace it
        message = "Ouverture…";
        DiskRef.get().urls(x.path, function (err, urls) {
            if (!self.alive) return;
            if (err) { self.message = "Erreur : " + err; return; }
            var push = function (it) {
                if (!self.alive) return;
                self.message = "";
                self.stack.push("pages/PlayerPage.qml", { item: it, localUrls: urls });
            };
            var open = function (key) {
                if (!key) return push({ title: name, type: "local" });
                Plex.metadata(key, function (e, m) { push(!e && m && m.ratingKey ? m : { title: name, type: "local" }); });
            };
            if (rk) open(rk); else Plex.findEpisode(name, function (e, key) { open(key); });   // folder from before the [tag]
        });
    }

    Timer { interval: 5000; repeat: true; running: page.downloading; onTriggered: page.load() }

    function remove(x) {
        var self = page;
        confirm = null;
        message = "Suppression…";
        DiskRef.get().remove(x, function (err) {
            if (!self.alive) return;
            if (err) { self.message = "Erreur : " + err; return; }
            removeTimer.start();   // Freebox OS deletes in the background
        });
    }
    Timer { id: removeTimer; interval: 1500; onTriggered: page.load() }

    Keys.onPressed: {
        var k = event.key;
        if (confirm) {
            if (k === Qt.Key_Enter) remove(confirm);
            else if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu) confirm = null;
            else return;
            event.accepted = true;
        } else if ((k === Qt.Key_Menu || k === Qt.Key_M) && rows.count && list.currentIndex >= 0) {
            confirm = rows.get(list.currentIndex);
            event.accepted = true;
        }
    }

    Keys.onReturnPressed: {   // runs before onPressed (Qt calls the specific key handler first)
        if (confirm)
            remove(confirm);
        else if (rows.count && list.currentIndex >= 0 && rows.get(list.currentIndex).info === "")
            play(rows.get(list.currentIndex));
        else if (!rows.count)
            load();
    }

    Text {
        x: 60; y: 36
        text: "Téléchargements"
        color: "white"; font.pixelSize: 40; font.bold: true
    }
    Text {
        x: 60; y: 92
        text: page.space
        color: "#b4b4bc"; font.pixelSize: 22
    }
    KeyHint {
        anchors { right: parent.right; rightMargin: 60; top: parent.top; topMargin: 48 }
        keys: [{ key: "ok", text: "lire" }, { key: "green", text: "supprimer" }, { key: "back", text: "retour" }]
    }

    ListView {
        id: list
        x: 60; y: 140; width: parent.width - 120; height: parent.height - y - 40
        spacing: 6
        clip: true
        focus: true
        boundsBehavior: Flickable.StopAtBounds
        highlightMoveDuration: 0
        highlightResizeDuration: 0
        model: ListModel { id: rows }
        delegate: Rectangle {
            property bool hot: ListView.isCurrentItem && list.activeFocus
            width: list.width; height: 64; radius: 6
            color: hot ? "#E5A00D" : "transparent"
            Text {
                x: 20; width: parent.width - 260; anchors.verticalCenter: parent.verticalCenter
                text: name; font.pixelSize: 26; elide: Text.ElideRight
                color: parent.hot ? "#101014" : "white"
            }
            Text {
                anchors { right: parent.right; rightMargin: 20; verticalCenter: parent.verticalCenter }
                text: (info === "" ? "Prêt" : info) + (bytes > 0 ? "  ·  " + DiskRef.get().sizeText(bytes) : "")
                font.pixelSize: 22
                color: parent.hot ? "#101014" : info === "" ? "#2BA84A" : "#b4b4bc"
            }
        }
    }

    Text {
        visible: page.message !== ""
        anchors.centerIn: parent
        width: parent.width - 200
        text: page.message
        color: "#b4b4bc"; font.pixelSize: 26
        horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
    }

    Rectangle {   // delete confirmation
        visible: page.confirm !== null
        anchors.centerIn: parent
        width: Math.min(700, parent.width - 120); height: 170; radius: 8
        color: "#202026"; border.color: "#E5A00D"; border.width: 2
        Text {
            x: 30; y: 26; width: parent.width - 60
            text: page.confirm ? "Supprimer « " + page.confirm.name + " » du disque Freebox ?" : ""
            color: "white"; font.pixelSize: 26; wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight
        }
        KeyHint {
            x: 30; y: parent.height - 50
            keys: [{ key: "ok", text: "supprimer" }, { key: "back", text: "annuler" }]
        }
    }
}
