import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex

FocusScope {
    id: page

    property var stack
    property bool alive: true
    readonly property string loadingText: "Chargement…"
    readonly property int rowHeight: 320

    anchors.fill: parent
    Component.onDestruction: alive = false

    // Rows: rid = "continue", a section key (recently added) or "lib".
    // Each row keeps its items as a nested list and its horizontal position in rowPos.
    ListModel { id: rows }

    function findRow(rid) {
        for (var i = 0; i < rows.count; ++i)
            if (rows.get(i).rid === rid)
                return i;
        return -1;
    }

    function addRow(at, rid, title) {
        rows.insert(at, { rid: rid, rowTitle: title, rowStatus: loadingText, rowPos: 0, rowItems: [] });
    }

    function two(n) {
        n = parseInt(n, 10) || 0;
        return n < 10 ? "0" + n : "" + n;
    }

    function entry(m) {
        var ep = m.type === "episode";
        return {
            ratingKey: String(m.ratingKey),
            type: String(m.type),
            title: ep ? "S" + two(m.parentIndex) + "E" + two(m.index) + " · " + (m.grandparentTitle || "") : String(m.title || ""),
            thumb: String((ep && m.grandparentThumb) || m.thumb || ""),
            progress: m.viewOffset && m.duration ? m.viewOffset / m.duration : 0
        };
    }

    function fill(rid, err, list) {
        var i = findRow(rid);
        if (i < 0) {
            // Only "Reprendre" comes back after being removed (refresh in activated()).
            if (err || !list.length)
                return;
            var atTop = rowsView.currentIndex <= 0;
            addRow(0, rid, "Reprendre");
            // The view keeps the focused row, which would leave the new top row cut off above it.
            if (atTop)
                rowsView.currentIndex = 0;
            i = 0;
        }
        if (err)
            rows.setProperty(i, "rowStatus", "Échec du chargement — OK = réessayer");
        else if (!list.length)
            rows.remove(i);
        else {
            // Fill the nested model in place: replacing the role does not reach an existing delegate.
            var m = rows.get(i).rowItems;
            m.clear();
            m.append(list);
            rows.setProperty(i, "rowStatus", "");
        }
    }

    function load(rid) {
        var self = page;   // after destruction, context lookups (alive, page) throw ReferenceError
        var i = findRow(rid);
        if (i >= 0 && rows.get(i).rowStatus !== "")
            rows.setProperty(i, "rowStatus", loadingText);
        function done(err, list) {
            if (self.alive)
                fill(rid, err, err ? [] : (list || []).map(entry));
        }
        if (rid === "continue") {
            Plex.continueWatching(done);
        } else if (rid === "lib") {
            Plex.sections(function (err, secs) {
                if (!self.alive)
                    return;
                secs = err ? [] : secs || [];
                for (var k = 0; k < secs.length; ++k) {
                    addRow(findRow("lib"), String(secs[k].key), "Ajoutés récemment — " + secs[k].title);
                    load(String(secs[k].key));
                }
                fill(rid, err, secs.map(function (s) {
                    return { ratingKey: String(s.key), type: "section", title: String(s.title || ""), thumb: "", progress: 0 };
                }));
            });
        } else {
            Plex.recentlyAdded(rid, done);
        }
    }

    function open(e) {
        if (!e)
            return;
        if (e.type === "section")
            stack.push("pages/LibraryPage.qml", { sectionKey: e.ratingKey, title: e.title });
        else if (e.type === "movie" || e.type === "episode")
            stack.push("pages/DetailPage.qml", { ratingKey: e.ratingKey });
        else if (e.type === "show" || e.type === "season")
            stack.push("pages/ShowPage.qml", { ratingKey: e.ratingKey });
    }

    function activated() {
        load("continue");
    }

    Component.onCompleted: {
        addRow(0, "continue", "Reprendre");
        addRow(1, "lib", "Bibliothèques");
        load("continue");
        load("lib");
    }

    Keys.onPressed: {
        if (event.key === Qt.Key_Menu || event.key === Qt.Key_M) {
            menu.visible = true;
            menu.forceActiveFocus();
            event.accepted = true;
        }
    }

    ListView {
        id: rowsView
        anchors.fill: parent
        focus: true
        model: rows
        cacheBuffer: 2 * page.rowHeight
        highlightRangeMode: ListView.ApplyRange
        preferredHighlightBegin: 70
        preferredHighlightEnd: 70 + page.rowHeight
        highlightMoveDuration: 150
        boundsBehavior: Flickable.StopAtBounds

        header: Item {
            width: rowsView.width
            height: 70
            Text {
                x: 40
                anchors.verticalCenter: parent.verticalCenter
                text: (Plex.state().server || {}).name || ""
                color: "#b4b4bc"
                font.pixelSize: 24
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: 40
                anchors.verticalCenter: parent.verticalCenter
                text: "Touche verte : menu"
                color: "#6e6e78"
                font.pixelSize: 22
            }
        }

        delegate: FocusScope {
            id: row
            readonly property int rowIndex: index
            width: rowsView.width
            height: page.rowHeight

            Keys.onReturnPressed: {
                if (rowStatus === "")
                    page.open(rowItems.get(list.currentIndex));
                else if (rowStatus !== page.loadingText)
                    page.load(rid);
            }

            Text {
                x: 40
                text: rowTitle
                color: "white"
                font.pixelSize: 28
                font.bold: true
            }

            Text {
                x: 40
                y: 60
                visible: rowStatus !== ""
                text: rowStatus
                color: row.activeFocus ? "#E5A00D" : "#b4b4bc"
                font.pixelSize: 24
            }

            ListView {
                id: list
                x: 40
                y: 48
                width: parent.width - 40
                height: 260
                focus: true
                visible: rowStatus === ""
                orientation: ListView.Horizontal
                spacing: 24
                model: rowItems
                currentIndex: rowPos
                onCurrentIndexChanged: if (currentIndex >= 0) rows.setProperty(row.rowIndex, "rowPos", currentIndex)
                highlightRangeMode: ListView.ApplyRange
                preferredHighlightBegin: 0
                preferredHighlightEnd: width - 190
                highlightMoveDuration: 150
                boundsBehavior: Flickable.StopAtBounds
                delegate: Poster {
                    title: model.title
                    thumb: model.thumb
                    progress: model.progress
                }
            }
        }
    }

    Text {
        anchors.centerIn: parent
        visible: rows.count === 0
        text: "Aucune bibliothèque de films ou de séries sur ce serveur"
        color: "#b4b4bc"
        font.pixelSize: 26
    }

    Rectangle {
        id: menu
        visible: false
        x: parent.width - width - 40
        y: 60
        width: 320
        height: 64
        radius: 6
        color: "#24242c"
        border.color: "#E5A00D"
        border.width: 4

        Text {
            anchors.centerIn: parent
            text: "Se déconnecter"
            color: "white"
            font.pixelSize: 24
        }

        // Swallows every key while open: Back closes the menu instead of popping.
        Keys.onPressed: {
            if (event.key === Qt.Key_Return) {
                Plex.logout();
                page.stack.clear("pages/LoginPage.qml");
            } else if (event.key === Qt.Key_Back || event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace
                       || event.key === Qt.Key_Menu || event.key === Qt.Key_M) {
                menu.visible = false;
                rowsView.forceActiveFocus();
            }
            event.accepted = true;
        }
    }
}
