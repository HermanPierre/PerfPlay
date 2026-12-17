import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex

FocusScope {
    id: page

    property var stack
    property string sectionKey
    property string title
    property bool alive: true
    property bool busy: false
    property int total: -1      // totalSize, -1 until the first page
    property string status: ""

    anchors.fill: parent
    Component.onDestruction: alive = false
    Component.onCompleted: more()

    ListModel { id: items }

    // One request in flight at most, starting at the loaded count: a page is never requested twice.
    function more() {
        if (busy || (total >= 0 && items.count >= total))
            return;
        var self = page;   // after destruction, context lookups (alive, page) throw ReferenceError
        busy = true;
        status = items.count ? "" : "Chargement…";
        Plex.sectionItems(sectionKey, items.count, 50, function (err, res) {
            if (!self.alive)
                return;
            if (err) {
                busy = false;
                status = "Impossible de charger la bibliothèque — OK = réessayer";
                return;
            }
            status = "";
            var list = (res && res.items) || [];
            for (var i = 0; i < list.length; ++i) {
                var m = list[i];
                items.append({ ratingKey: String(m.ratingKey), type: String(m.type), title: String(m.title || ""), thumb: String(m.thumb || "") });
            }
            total = list.length ? Math.max(parseInt(res.totalSize, 10) || 0, items.count) : items.count;
            busy = false;   // only now: appending moves currentIndex, which calls more()
        });
    }

    function open(e) {
        if (e.type === "movie" || e.type === "episode")
            stack.push("pages/DetailPage.qml", { ratingKey: e.ratingKey });
        else if (e.type === "show" || e.type === "season")
            stack.push("pages/ShowPage.qml", { ratingKey: e.ratingKey });
    }

    Keys.onReturnPressed: {
        if (status !== "" && !busy)
            more();
        else if (grid.currentIndex >= 0)
            open(items.get(grid.currentIndex));
    }

    GridView {
        id: grid
        anchors.fill: parent
        anchors.leftMargin: 60
        anchors.rightMargin: 20
        focus: true
        model: items
        cellWidth: 200
        cellHeight: 300
        highlightRangeMode: GridView.ApplyRange
        preferredHighlightBegin: 90
        preferredHighlightEnd: 690
        highlightMoveDuration: 100
        boundsBehavior: Flickable.StopAtBounds
        onCurrentIndexChanged: if (currentIndex >= items.count - 12) page.more()   // within 2 rows of 6

        header: Text {
            width: grid.width - 40
            height: 90
            verticalAlignment: Text.AlignVCenter
            text: page.title + (page.total >= 0 ? " — " + page.total + (page.total > 1 ? " éléments" : " élément") : "")
            elide: Text.ElideRight
            color: "white"
            font.pixelSize: 32
            font.bold: true
        }

        delegate: Poster {
            width: 160
            height: 240
            title: model.title
            thumb: model.thumb
        }
    }

    Rectangle {
        visible: page.status !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        y: items.count ? parent.height - height - 20 : (parent.height - height) / 2
        width: msg.width + 48
        height: 56
        radius: 6
        color: "#e0202028"

        Text {
            id: msg
            anchors.centerIn: parent
            text: page.status
            color: "#E5A00D"
            font.pixelSize: 24
        }
    }
}
