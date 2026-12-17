import QtQuick 2.7
import "../components"
import "../plex/DiskRef.js" as DiskRef

// Offline copies on the Freebox Server disk (app/plex/Disk.qml). Refreshes while something downloads.
FocusScope {
    id: page
    property var stack
    property bool alive: true
    property string message: "Chargement…"
    property bool downloading: false

    anchors.fill: parent
    Component.onCompleted: load()
    Component.onDestruction: alive = false
    function activated() { load(); }

    function load() {
        var self = page, disk = DiskRef.get();
        if (!disk) { message = "Disque Freebox indisponible"; return; }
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

    function play(x) {
        var self = page;
        message = "Ouverture…";
        DiskRef.get().urls(x.path, function (err, urls) {
            if (!self.alive) return;
            if (err) { self.message = "Erreur : " + err; return; }
            self.message = "";
            self.stack.push("pages/PlayerPage.qml", { item: { title: x.name, type: "local" }, localUrls: urls });
        });
    }

    Timer { interval: 5000; repeat: true; running: page.downloading; onTriggered: page.load() }

    Keys.onReturnPressed: {
        if (rows.count && list.currentIndex >= 0 && rows.get(list.currentIndex).info === "")
            play(rows.get(list.currentIndex));
        else if (!rows.count)
            load();
    }

    Text {
        x: 60; y: 36
        text: "Téléchargements"
        color: "white"; font.pixelSize: 40; font.bold: true
    }
    KeyHint {
        anchors { right: parent.right; rightMargin: 60; top: parent.top; topMargin: 48 }
        keys: [{ key: "ok", text: "lire" }, { key: "back", text: "retour" }]
    }

    ListView {
        id: list
        x: 60; y: 120; width: parent.width - 120; height: parent.height - y - 40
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
                text: info === "" ? "Prêt" : info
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
}
