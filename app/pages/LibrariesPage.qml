import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex

// Every movie/show library of the server, favorites or not (Home shows only the favorites when there are some).
FocusScope {
    id: page
    property var stack
    property bool alive: true
    property var libs: []
    property string status: "Chargement…"
    anchors.fill: parent

    Component.onDestruction: alive = false
    Component.onCompleted: load()

    function load() {
        var self = page;
        status = "Chargement…";
        Plex.sections(function (err, secs) {
            if (!self.alive)
                return;
            libs = err ? [] : secs || [];
            status = err ? "Impossible de charger les bibliothèques — OK = réessayer" : libs.length ? "" : "Aucune bibliothèque";
            list.forceActiveFocus();
        });
    }

    Text {
        id: header
        x: 60
        y: 30
        text: "Toutes les bibliothèques"
        color: "white"
        font.pixelSize: 32
        font.bold: true
    }

    ListView {
        id: list
        anchors { left: parent.left; right: parent.right; top: header.bottom; bottom: hint.top; leftMargin: 60; rightMargin: 60; topMargin: 24; bottomMargin: 16 }
        focus: true
        model: page.libs
        spacing: 8
        clip: true
        highlightMoveDuration: 0
        boundsBehavior: Flickable.StopAtBounds
        onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
        delegate: Rectangle {
            id: row
            width: list.width
            height: 72
            color: row.ListView.isCurrentItem && list.activeFocus ? "#E5A00D" : "#26262c"
            Text {
                x: 24
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - 200
                elide: Text.ElideRight
                text: modelData.title
                color: row.ListView.isCurrentItem && list.activeFocus ? "black" : "white"
                font.pixelSize: 28
                font.bold: true
            }
            Text {
                anchors { right: parent.right; rightMargin: 24; verticalCenter: parent.verticalCenter }
                text: modelData.type === "show" ? "Séries" : "Films"
                color: row.ListView.isCurrentItem && list.activeFocus ? "black" : "#b4b4bc"
                font.pixelSize: 22
            }
        }
        Keys.onReturnPressed: {
            var s = page.libs[currentIndex];
            if (s)
                page.stack.push("pages/LibraryPage.qml", { sectionKey: String(s.key), title: String(s.title || ""), kind: String(s.type) });
            else if (page.status.indexOf("OK") >= 0)
                page.load();
        }
    }

    Text {
        visible: page.status !== ""
        anchors.centerIn: parent
        text: page.status
        color: "#E5A00D"
        font.pixelSize: 24
    }

    KeyHint {
        id: hint
        anchors { left: parent.left; bottom: parent.bottom; leftMargin: 60; bottomMargin: 30 }
        keys: [{ key: "ok", text: "ouvrir" }, { key: "back", text: "retour" }]
    }
}
