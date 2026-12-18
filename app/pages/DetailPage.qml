import QtQuick 2.7
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef
import "../components"

// Movie/episode detail. Audio/subtitle choice is stored server-side (selectStreams): the box cannot switch tracks.
FocusScope {
    id: page
    property var stack
    property string ratingKey
    property bool alive: true
    property var item: ({})
    // shortcut: always Media[0] (no version picker in v1), add one if multi-version libraries matter.
    readonly property var part: (((item.Media || [])[0] || {}).Part || [])[0] || {}
    property string message: ""
    property var retry: null
    property string picker: ""      // "", "audio" or "subs"
    property string dlState: ""     // Disk.status() of this item: "", "ready", "NN %", "error"
    property bool fromShow: false   // pushed by ShowPage: "Saisons et épisodes" just goes back to it

    anchors.fill: parent
    Component.onCompleted: load()
    Component.onDestruction: alive = false

    // Back from PlayerPage: viewOffset changed.
    function activated() { load(); }

    function fail(err, again) {
        message = "Erreur (" + err + "). OK = réessayer";
        retry = again;
    }

    function load() {
        if (!item.ratingKey) message = "Chargement…";
        var self = page;   // after destruction, context lookups (alive, page) throw ReferenceError
        Plex.metadata(ratingKey, function (err, m) {
            if (!self.alive) return;
            if (err || !m) return fail(err || "vide", load);
            var first = !item.ratingKey;
            item = m;
            message = "";
            retry = null;
            dlState = Plex.downloadPath(m.ratingKey) ? "ready" : "";
            refresh();
            if (dlState && DiskRef.get()) refreshDl();
            if (first || buttons.activeFocus) {   // not while the picker, a panel or a pushed page has the focus
                buttons.currentIndex = 0;
                buttons.forceActiveFocus();
            }
            Plex.applyShowTracks(m, function (e2, changed) {   // same languages as the last episode of this show
                if (self.alive && changed && self.item === m) self.refresh();
            });
        });
    }

    function two(n) { n = parseInt(n) || 0; return (n < 10 ? "0" : "") + n; }
    function clock(ms) {
        var t = Math.floor(ms / 1000);
        return Math.floor(t / 3600) + ":" + two(Math.floor(t / 60) % 60) + ":" + two(t % 60);
    }
    function minutes(ms) {
        var m = Math.round((parseInt(ms) || 0) / 60000);
        return !m ? "" : m < 60 ? m + " min" : Math.floor(m / 60) + " h " + two(m % 60);
    }
    function tech() {
        var m = (item.Media || [])[0] || {}, r = String(m.videoResolution || "");
        var ch = { 1: "mono", 2: "stéréo", 6: "5.1", 8: "7.1" }[m.audioChannels] || m.audioChannels || "";
        var bytes = Number(((m.Part || [])[0] || {}).size) || 0;
        var size = bytes >= 1073741824 ? (bytes / 1073741824).toFixed(1).replace(".", ",") + " Go"
            : bytes ? Math.round(bytes / 1048576) + " Mo" : "";
        return [/^\d+$/.test(r) ? r + "p" : r.toUpperCase(), size, String(m.videoCodec || "").toUpperCase(),
                (String(m.audioCodec || "").toUpperCase() + " " + ch).trim()].filter(Boolean).join(" · ");
    }
    function trackName(s) { return s.displayTitle || s.language || s.codec || "?"; }

    // Like the green menu: download, then the button shows the progress and leads to Téléchargements.
    function download() {
        if (dlState)
            return stack.push("pages/DownloadsPage.qml");
        var self = page, it = item;
        message = "Envoi à la Freebox…";
        setDl("…");   // a second OK opens Téléchargements instead of creating a second task
        DiskRef.get().download(it, function (err) {
            if (!self.alive) return;
            if (err) {
                if (self.item === it) self.setDl("");
                return self.fail(err, self.download);
            }
            self.message = "";
            if (self.item === it) self.setDl("0 %");
        });
    }
    // Only the download button's label: a refresh() would rebuild every button and re-wrap the summary every 2 s.
    function setDl(state) {
        if (state === dlState) return;
        dlState = state;
        var n = buttonModel.count - 1;
        if (n >= 0 && buttonModel.get(n).act === "download")
            buttonModel.setProperty(n, "label", DiskRef.get().label(state, Number(part.size) || 0));
    }
    function refreshDl() {
        var self = page, it = item;
        DiskRef.get().status(it.ratingKey, function (st) { if (self.alive && self.item === it) self.setDl(st); });
    }

    function refresh() {
        var off = parseInt(item.viewOffset) || 0, a = Plex.selectedStream(part, 2), s = Plex.selectedStream(part, 3), i = buttons.currentIndex;
        buttonModel.clear();
        if (off) buttonModel.append({ act: "resume", label: "Reprendre à " + clock(off) });
        buttonModel.append({ act: "start", label: off ? "Lire depuis le début" : "Lire" });
        if (a) buttonModel.append({ act: "audio", label: "Audio : " + trackName(a) });
        // Also with no subtitle at all: the picker leads to the online search.
        if (part.id) buttonModel.append({ act: "subs", label: "Sous-titres : " + (s ? trackName(s) : "Aucun") });
        if (item.type === "episode" && item.grandparentRatingKey) buttonModel.append({ act: "show", label: "Saisons et épisodes" });
        if (DiskRef.get() && DiskRef.get().available && part.key)
            buttonModel.append({ act: "download", label: DiskRef.get().label(dlState, Number(part.size) || 0) });
        buttons.currentIndex = Math.min(Math.max(i, 0), buttonModel.count - 1);
    }

    function openPicker(kind) {
        var t = kind === "audio" ? 2 : 3, list = Plex.streamsOf(part, t), sel = Plex.selectedStream(part, t), cur = 0;
        pickModel.clear();
        if (kind === "subs") pickModel.append({ sid: "0", label: "Aucun" });
        for (var i = 0; i < list.length; ++i) {
            if (list[i] === sel) cur = pickModel.count;
            pickModel.append({ sid: String(list[i].id), label: trackName(list[i]) });
        }
        if (kind === "subs") pickModel.append({ sid: "search", label: "Rechercher des sous-titres…" });
        picker = kind;
        pickList.currentIndex = cur;
        pickList.forceActiveFocus();
    }

    function closePicker() {
        picker = "";
        buttons.forceActiveFocus();
    }

    // SubtitleSearch: m = the item reloaded, its new subtitle already selected on the server.
    function subsAdded(m) {
        item = m;
        Plex.rememberTracks(m);
        message = "";
        retry = null;
        refresh();
    }

    function choose(kind, sid) {
        var type = kind === "audio" ? 2 : 3;
        closePicker();
        var self = page;
        Plex.selectStreams(part.id, type === 2 ? sid : undefined, type === 3 ? sid : undefined, function (err) {
            if (!self.alive) return;
            if (err) return fail(err, function () { choose(kind, sid); });
            // Mirror the server-side choice locally so Plex.canDirectPlay(item) sees it.
            Plex.streamsOf(part, type).forEach(function (st) { st.selected = String(st.id) === sid; });
            Plex.rememberTracks(item);
            message = "";
            retry = null;
            refresh();
        });
    }

    Keys.onPressed: {
        if (event.key !== Qt.Key_Menu && event.key !== Qt.Key_M) return;
        if (item.ratingKey && picker === "") itemMenu.open(item);
        event.accepted = true;
    }
    Keys.onReturnPressed: {
        if (retry) {
            var f = retry;
            retry = null;
            f();
            return;
        }
        var act = buttons.currentIndex < 0 ? "" : buttonModel.get(buttons.currentIndex).act;
        if (act === "audio" || act === "subs")
            openPicker(act);
        else if (act === "download")
            download();
        else if (act === "show" && fromShow)
            stack.pop();
        else if (act === "show")
            stack.push("pages/ShowPage.qml", { ratingKey: String(item.grandparentRatingKey), seasonKey: String(item.parentRatingKey || "") });
        else if (act)
            stack.push("pages/PlayerPage.qml", { item: item, offsetMs: act === "resume" ? parseInt(item.viewOffset) : 0 });
    }

    Timer {   // download progress on the button, only while the page is shown
        interval: 2000
        repeat: true
        running: page.visible && /%$/.test(page.dlState)
        onTriggered: page.refreshDl()
    }

    Image {
        anchors.fill: parent
        source: Plex.imageUrl(item.art || item.grandparentArt, width, height)
        sourceSize.width: width; sourceSize.height: height
        asynchronous: true; cache: true; smooth: false; fillMode: Image.PreserveAspectCrop
    }
    Rectangle { anchors.fill: parent; color: "#101014"; opacity: 0.8 }

    Image {
        x: 60; y: 50; width: 240; height: 360
        source: Plex.imageUrl(item.grandparentThumb || item.thumb, 240, 360)
        sourceSize.width: 240; sourceSize.height: 360
        asynchronous: true; cache: true; smooth: false; fillMode: Image.PreserveAspectCrop
    }

    Column {
        x: 340; y: 44; width: parent.width - x - 60
        spacing: 10

        Text {
            width: parent.width
            text: (item.type === "episode" ? item.grandparentTitle : item.title) || ""
            color: "white"; font.pixelSize: 40; font.bold: true; elide: Text.ElideRight
        }
        Text {
            visible: item.type === "episode"
            width: parent.width
            text: "S" + two(item.parentIndex) + "E" + two(item.index) + " · " + (item.title || "")
            color: "white"; font.pixelSize: 28; elide: Text.ElideRight
        }
        Text {
            text: [item.year, minutes(item.duration)].filter(Boolean).join(" · ")
            color: "#B0B0B8"; font.pixelSize: 22
        }
        Text {
            width: parent.width
            text: item.summary || ""
            textFormat: Text.PlainText   // server text: rich text would let the box fetch any <img> URL
            color: "white"; font.pixelSize: 22
            // fewer summary lines when there are more buttons, so the last button stays on screen (685 px tall)
            wrapMode: Text.WordWrap; maximumLineCount: Math.max(2, 8 - buttonModel.count); elide: Text.ElideRight
        }
        Text {
            text: tech()
            color: "#B0B0B8"; font.pixelSize: 22
        }
        ListView {
            id: buttons
            width: 560; height: count * 60 - 8
            spacing: 8
            interactive: false
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            keyNavigationEnabled: true   // defaults to interactive: Up/Down would not move between buttons
            model: ListModel { id: buttonModel }
            delegate: rowDelegate
        }
        Text {
            visible: message !== ""
            width: parent.width
            text: message
            color: "white"; font.pixelSize: 24; elide: Text.ElideRight
        }
    }

    Component {
        id: rowDelegate
        Rectangle {
            property bool hot: ListView.isCurrentItem && ListView.view.activeFocus
            width: ListView.view.width; height: 52; radius: 6
            color: hot ? "#E5A00D" : "#3A3A40"
            Text {
                x: 20; width: parent.width - 40; anchors.verticalCenter: parent.verticalCenter
                text: label; font.pixelSize: 24; elide: Text.ElideRight
                textFormat: Text.PlainText   // track names come from the file's tags
                color: parent.hot ? "#101014" : "white"
            }
            Tick {   // the copy is on the Freebox (model.act: picker rows have no such role)
                color: "#1F6FD6"
                icon: "../images/download.png"
                visible: model.act === "download" && page.dlState === "ready"
                anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
            }
        }
    }

    Rectangle {
        visible: picker !== ""
        anchors.centerIn: parent
        width: 640; height: Math.min(pickList.count * 60, 420) + 100; radius: 8
        color: "#202026"; border.color: "#E5A00D"; border.width: 2
        Text {
            x: 30; y: 22
            text: picker === "audio" ? "Audio" : "Sous-titres"
            color: "white"; font.pixelSize: 30; font.bold: true
        }
        ListView {
            id: pickList
            x: 20; y: 80; width: parent.width - 40; height: parent.height - 100
            spacing: 8
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            model: ListModel { id: pickModel }
            delegate: rowDelegate
            // Back closes the popup only; accepting the key keeps PageStack from popping the page.
            Keys.onPressed: {
                if (event.key === Qt.Key_Return && pickModel.get(currentIndex).sid === "search") {
                    closePicker();   // first: the search panel gives the focus back to what had it when it opened
                    subSearch.open(item);
                } else if (event.key === Qt.Key_Return)
                    choose(picker, pickModel.get(currentIndex).sid);
                else if (event.key === Qt.Key_Back || event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace)
                    closePicker();
                else
                    return;
                event.accepted = true;
            }
        }
    }

    SubtitleSearch {
        id: subSearch
        anchors.fill: parent
        onDone: page.subsAdded(item)
    }

    ItemMenu {
        id: itemMenu
        anchors.fill: parent
        stack: page.stack
        showInfo: false
        onChanged: page.load()
    }
}
