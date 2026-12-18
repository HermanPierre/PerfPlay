import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex

FocusScope {
    id: page

    property var stack
    property bool alive: true
    property bool busy: false
    property int gen: 0         // bumped on every text change: answers for an older text are dropped
    property int keepIndex: 0   // grid position to restore after a refresh (item menu change)
    property var results: []
    property string status: "Tapez au moins 2 lettres"

    anchors.fill: parent
    Component.onDestruction: alive = false

    // One request in flight at most; a stale answer runs us again for the current text.
    function run() {
        var q = field.text.trim();
        if (q.length < 2) {
            results = [];
            status = "Tapez au moins 2 lettres";
            return;
        }
        status = "Recherche…";
        if (busy)
            return;
        var self = page, g = gen;   // after destruction, context lookups throw ReferenceError
        busy = true;
        Plex.search(q, function (err, list) {
            if (!self.alive)
                return;
            self.busy = false;
            if (g !== self.gen) {
                if (!debounce.running)
                    self.run();
                return;
            }
            if (err) {
                self.results = [];
                self.status = "Impossible de rechercher — OK = réessayer";
                return;
            }
            self.results = list || [];
            self.status = self.results.length ? "" : "Aucun résultat";
            grid.currentIndex = Math.min(self.keepIndex, self.results.length - 1);
        });
    }

    function pad(n) {
        n = parseInt(n, 10) || 0;
        return n < 10 ? "0" + n : String(n);
    }

    function label(m) {
        if (m.type === "episode")
            return (m.grandparentTitle || "") + " · S" + pad(m.parentIndex) + "E" + pad(m.index);
        return String(m.title || "");
    }

    function open(m) {
        if (m.type === "movie" || m.type === "episode")
            stack.push("pages/DetailPage.qml", { ratingKey: String(m.ratingKey) });
        else if (m.type === "season")   // ShowPage takes the show's key, opened on that season
            stack.push("pages/ShowPage.qml", { ratingKey: String(m.parentRatingKey), seasonKey: String(m.ratingKey) });
        else
            stack.push("pages/ShowPage.qml", { ratingKey: String(m.ratingKey) });
    }

    Timer {
        id: debounce
        interval: 400
        onTriggered: page.run()
    }

    Rectangle {
        id: box
        anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: 60; rightMargin: 40; topMargin: 24 }
        height: 64
        radius: 6
        color: "#26262c"
        border.color: "#E5A00D"
        border.width: field.activeFocus ? 3 : 0

        Text {
            anchors.fill: field
            visible: field.text === ""
            text: "Rechercher un film, une série, un épisode…"
            color: "#7a7a86"
            font.pixelSize: 26
            verticalAlignment: Text.AlignVCenter
        }

        TextInput {
            id: field
            anchors { fill: parent; leftMargin: 20; rightMargin: 20 }
            verticalAlignment: TextInput.AlignVCenter
            focus: true
            color: "white"
            font.pixelSize: 26
            clip: true
            inputMethodHints: Qt.ImhNoPredictiveText
            cursorDelegate: Rectangle { width: 2; color: "#E5A00D"; visible: field.activeFocus }

            // The box shows Free's virtual keyboard through the Qt input method.
            onActiveFocusChanged: activeFocus ? Qt.inputMethod.show() : Qt.inputMethod.hide()
            onTextChanged: {
                page.gen++;
                page.keepIndex = 0;
                debounce.restart();
            }
            Keys.onReturnPressed: {
                Qt.inputMethod.show();
                if (page.status.indexOf("OK =") >= 0)
                    page.run();
            }
            Keys.onDownPressed: if (page.results.length) grid.forceActiveFocus()
        }
    }

    GridView {
        id: grid
        anchors { left: parent.left; right: parent.right; top: box.bottom; bottom: parent.bottom; leftMargin: 60; rightMargin: 20; topMargin: 24 }
        model: page.results
        cellWidth: 200
        cellHeight: 300
        cacheBuffer: 600
        highlightRangeMode: GridView.ApplyRange
        preferredHighlightBegin: 0
        preferredHighlightEnd: height - cellHeight
        highlightMoveDuration: 0
        boundsBehavior: Flickable.StopAtBounds

        Keys.onUpPressed: {
            if (currentIndex < Math.max(1, Math.floor(width / cellWidth)))
                field.forceActiveFocus();
            else
                event.accepted = false;
        }
        Keys.onReturnPressed: if (currentIndex >= 0) page.open(page.results[currentIndex])
        Keys.onPressed: {
            if ((event.key === Qt.Key_Menu || event.key === Qt.Key_M) && currentIndex >= 0) {
                event.accepted = true;
                itemMenu.open(page.results[currentIndex]);
            }
        }

        delegate: Poster {
            width: 160
            height: 240
            title: page.label(modelData)
            thumb: String(modelData.type === "episode" && modelData.grandparentThumb ? modelData.grandparentThumb : modelData.thumb || "")
            watched: modelData.type === "show" || modelData.type === "season"
                ? +modelData.leafCount > 0 && +modelData.viewedLeafCount >= +modelData.leafCount : +modelData.viewCount > 0 && !(+modelData.viewOffset > 0)
            downloaded: (modelData.type === "movie" || modelData.type === "episode") && !!Plex.downloadPath(modelData.ratingKey)
            downloading: Plex.downloadBusy(modelData.ratingKey)
        }
    }

    Rectangle {
        visible: page.status !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        y: page.results.length ? parent.height - height - 20 : (parent.height - height) / 2
        width: msg.width + 48
        height: 56
        radius: 6
        color: "#202028"

        Text {
            id: msg
            anchors.centerIn: parent
            text: page.status
            color: "#E5A00D"
            font.pixelSize: 24
        }
    }

    ItemMenu {
        id: itemMenu
        anchors.fill: parent
        stack: page.stack
        showInfo: true
        onChanged: {
            page.keepIndex = grid.currentIndex;
            page.gen++;
            page.run();
        }
    }
}
