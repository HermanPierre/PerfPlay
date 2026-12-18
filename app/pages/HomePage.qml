import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef

FocusScope {
    id: page

    property var stack
    property bool alive: true
    property bool hasProfiles: false
    property var lists: ({})       // rid -> raw items of the row (Plex Metadata, or library/search tiles)
    property string menuRid: ""    // row of the item the ItemMenu was opened on
    readonly property string loadingText: "Chargement…"
    readonly property int rowHeight: 320
    readonly property int libHeight: 210
    // Home appears only once every first-load row (and its visible posters) is in: no half-filled screen.
    property bool ready: false
    property int pending: 0        // first-load rows still waiting for their answer
    property int imgWait: 0        // posters created before ready, image not settled yet
    property string typed: ""      // last digits typed: "2512" toggles the Christmas theme (easter egg)

    anchors.fill: parent
    Component.onDestruction: alive = false

    // Rows: rid = "lib" (first), "continue", or a section key (recently added).
    // Each row keeps its tiles as a nested list and its horizontal position in rowPos.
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

    function tile(m) {
        var ep = m.type === "episode";
        return {
            title: ep ? "S" + two(m.parentIndex) + "E" + two(m.index) + " · " + (m.grandparentTitle || "") : String(m.title || ""),
            thumb: String((ep && m.grandparentThumb) || m.thumb || ""),
            progress: m.viewOffset && m.duration ? m.viewOffset / m.duration : 0,
            sub: m.sub || "",
            search: m.type === "search",
            watched: m.type === "show" ? m.leafCount > 0 && m.viewedLeafCount >= m.leafCount : m.viewCount > 0 && !(m.viewOffset > 0),   // in progress: the bar, not the tick
            downloaded: (m.type === "movie" || m.type === "episode") && !!Plex.downloadPath(m.ratingKey),
            downloading: Plex.downloadBusy(m.ratingKey)
        };
    }

    // ItemMenu entry (v1.3 fields), a plain object: it outlives the model rows that get refilled.
    function menuEntry(m, inContinue) {
        return {
            ratingKey: String(m.ratingKey), type: String(m.type), title: tile(m).title,
            viewCount: +m.viewCount || 0, viewOffset: +m.viewOffset || 0, duration: +m.duration || 0,
            leafCount: +m.leafCount || 0, viewedLeafCount: +m.viewedLeafCount || 0,
            grandparentRatingKey: String(m.grandparentRatingKey || ""), inContinue: inContinue
        };
    }

    function fill(rid, err, list) {
        if (!ready && --pending <= 0)
            settleTimer.start();
        var i = findRow(rid);
        if (i < 0) {
            // Only "Reprendre" comes back after being removed (refresh in activated()).
            if (err || !list.length)
                return;
            i = findRow("lib") + 1;
            addRow(i, rid, "Reprendre");
        }
        if (err)
            rows.setProperty(i, "rowStatus", "Échec du chargement — OK = réessayer");
        else if (!list.length)
            rows.remove(i);
        else {
            var moved = rid === "continue" && String(((lists[rid] || [])[0] || {}).ratingKey) !== String(list[0].ratingKey);
            lists[rid] = list;
            // Fill the nested model in place: replacing the role does not reach an existing delegate.
            // set() keeps the focused tile after an item menu action or a Back with nothing played;
            // "Reprendre" restarts on the first tile only when a new item came first (the one just played).
            var m = rows.get(i).rowItems, t = list.map(tile);
            if (moved)
                rows.setProperty(i, "rowPos", 0);
            if (m.count > t.length)
                m.remove(t.length, m.count - t.length);
            for (var j = 0; j < t.length; ++j) {
                if (j < m.count)
                    m.set(j, t[j]);
                else
                    m.append(t[j]);
            }
            rows.setProperty(i, "rowStatus", "");
        }
    }

    function load(rid) {
        if (!ready)
            ++pending;
        var self = page;   // after destruction, context lookups (alive, page) throw ReferenceError
        var i = findRow(rid);
        if (i >= 0 && rows.get(i).rowStatus !== "")
            rows.setProperty(i, "rowStatus", loadingText);
        function done(err, list) {
            if (self.alive)
                fill(rid, err, err ? [] : list || []);
        }
        if (rid === "continue") {
            Plex.continueWatching(done);
        } else if (rid === "lib") {
            Plex.sections(function (err, secs) {
                if (!self.alive)
                    return;
                // Server down (not a refusal: the disk is shared, a restricted profile must not reach the others' copies
                // while Plex answers): retry, or the Freebox copies, which play without Plex (DownloadsPage offline).
                if (err && Plex.unreachable(err) && DiskRef.get() && DiskRef.get().available)
                    return fill(rid, null, [{ type: "retry", title: "Serveur Plex injoignable", sub: "OK = réessayer" },
                                            { type: "offline", title: "Voir les fichiers téléchargés", sub: "sur la Freebox" }]);
                if (err)
                    return fill(rid, err, []);   // no favorites lookup: nothing to show, and no extra wait on plex.tv
                secs = secs || [];
                // Favorite libraries only when there are some (Plex behaviour); the others stay reachable
                // through "Toutes les bibliothèques", never on Home.
                Plex.favoriteLibraries(function (e2, favs) {
                    if (!self.alive)
                        return;
                    var shown = favs.map(function (key) {
                        return secs.filter(function (s) { return String(s.key) === key; })[0];
                    }).filter(Boolean);
                    if (!shown.length)
                        shown = secs;
                    for (var k = 0; k < shown.length; ++k) {
                        addRow(rows.count, String(shown[k].key), "Ajoutés récemment — " + shown[k].title);
                        load(String(shown[k].key));
                    }
                    var disk = DiskRef.get() && DiskRef.get().available
                        ? [{ type: "downloads", title: "Téléchargements", sub: "Disque Freebox" }] : [];
                    fill(rid, err, [{ type: "search", title: "Rechercher", sub: "" }].concat(disk, shown.map(function (s) {
                        return { type: "section", ratingKey: String(s.key), title: String(s.title || ""), kind: String(s.type),
                                 sub: s.type === "show" ? "Séries" : "Films" };
                    }), shown.length < secs.length
                        ? [{ type: "all", title: "Toutes les bibliothèques", sub: secs.length + " bibliothèques" }] : []));
                });
            });
        } else {
            Plex.recentlyAdded(rid, done);
        }
    }

    function open(m) {
        if (!m)
            return;
        if (m.type === "search")
            stack.push("pages/SearchPage.qml");
        else if (m.type === "all")
            stack.push("pages/LibrariesPage.qml");
        else if (m.type === "downloads")
            stack.push("pages/DownloadsPage.qml");
        else if (m.type === "offline")
            stack.push("pages/DownloadsPage.qml", { offline: true });
        else if (m.type === "retry")
            reconnect();
        else if (m.type === "section")
            stack.push("pages/LibraryPage.qml", { sectionKey: m.ratingKey, title: m.title, kind: m.kind });
        else if (m.type === "movie" || m.type === "episode")
            stack.push("pages/DetailPage.qml", { ratingKey: String(m.ratingKey) });
        else if (m.type === "show")
            stack.push("pages/ShowPage.qml", { ratingKey: String(m.ratingKey) });
    }

    // The saved server may have a new LAN IP or token: look it up again on plex.tv, keep the old one if that fails.
    function reconnect() {
        var self = page, mid = (Plex.state().server || {}).machineIdentifier;
        rows.setProperty(findRow("lib"), "rowStatus", loadingText);
        Plex.listServers(function (err, list) {
            var s = (list || []).filter(function (x) { return x.machineIdentifier === mid; })[0];
            if (!self.alive)
                return;
            if (!s)
                return self.load("lib");
            Plex.connect(s, function () {   // connect() replaces the saved server only on success
                if (self.alive)
                    self.load("lib");
            });
        });
    }

    function accountEntries() {
        var a = [{ label: "Se déconnecter", run: function () { Plex.logout(); page.stack.clear("pages/LoginPage.qml"); } }];
        if (hasProfiles)
            a.unshift({ label: "Changer de profil", run: function () { page.stack.clear("pages/ProfilePage.qml"); } });
        a.push({ label: "Infos sur l'application", run: function () {
            menu.visible = false;
            rowsView.forceActiveFocus();
            page.stack.push("pages/AboutPage.qml");
        } });
        return a;
    }

    function openMenu() {
        var r = rows.get(rowsView.currentIndex);
        var m = r && r.rowStatus === "" ? (lists[r.rid] || [])[r.rowPos] : null;
        if (m && /^(movie|episode|show|season)$/.test(m.type)) {
            menuRid = r.rid;
            itemMenu.open(menuEntry(m, r.rid === "continue"), accountEntries());
        } else {
            menu.entries = accountEntries();
            menu.sel = 0;
            menu.visible = true;
            menu.forceActiveFocus();
        }
    }

    function refreshAfter() {
        load("continue");
        if (menuRid !== "continue")
            load(menuRid);
    }

    function activated() {
        load("continue");
        var r = rowsView.currentIndex >= 0 ? rows.get(rowsView.currentIndex) : null;   // the row the title was opened from: its ticks
        if (r && r.rid !== "lib" && r.rid !== "continue")
            load(r.rid);
    }

    Component.onCompleted: {
        addRow(0, "lib", "Bibliothèques");
        addRow(1, "continue", "Reprendre");
        load("lib");
        load("continue");
        hasProfiles = !!Plex.state().profile;   // without a profile, ProfilePage or LoginPage just found fewer than 2 users
    }

    Keys.onPressed: {
        if (event.key === Qt.Key_Menu || event.key === Qt.Key_M) {
            openMenu();
            event.accepted = true;
        } else if (hasProfiles && (event.key === Qt.Key_Back || event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace)) {
            stack.clear("pages/ProfilePage.qml");   // Back on Home of a Plex Home account: "Qui regarde ?", not quit
            event.accepted = true;
        } else if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9) {
            typed = (typed + (event.key - Qt.Key_0)).slice(-4);
            if (typed === "2512") {
                rowsView.headerItem.festive.toggle();
                typed = "";
            }
            event.accepted = true;
        }
    }

    Component {
        id: posterTile
        Poster {
            title: model.title
            thumb: model.thumb
            progress: model.progress
            watched: model.watched
            downloaded: model.downloaded
            downloading: model.downloading
            Component.onCompleted: if (!page.ready && thumb) ++page.imgWait
            onImageDone: if (!page.ready) --page.imgWait
        }
    }

    Component {
        id: libTile
        Rectangle {
            id: lt
            width: 300
            height: 140
            color: lt.activeFocus ? "#E5A00D" : "#26262c"
            Text {
                x: 20
                y: 20
                width: lt.width - 40
                text: model.title
                wrapMode: Text.WordWrap   // long names ("Téléchargements", "Toutes les bibliothèques") on 2 lines
                maximumLineCount: 2
                elide: Text.ElideRight
                color: lt.activeFocus ? "black" : "white"
                font.pixelSize: 28
                font.bold: true
            }
            Text {
                x: 20
                y: lt.height - 48
                text: model.sub
                color: lt.activeFocus ? "black" : "#b4b4bc"
                font.pixelSize: 22
            }
            Image {
                visible: model.search
                anchors { right: parent.right; bottom: parent.bottom; margins: 20 }
                source: lt.activeFocus ? "../images/search-dark.png" : "../images/search.png"
            }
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
        highlightMoveDuration: 0
        highlightResizeDuration: 0
        boundsBehavior: Flickable.StopAtBounds

        header: Item {
            property alias festive: garland
            width: rowsView.width
            height: 70
            Festive {
                id: garland
                width: parent.width
                twinkle: rowsView.contentY < rowsView.originY + 70   // header (70 px) still on screen
            }
            Text {
                id: serverName
                x: 40
                anchors.verticalCenter: parent.verticalCenter
                text: ((Plex.state().server || {}).name || "") + (Plex.state().profile ? " · " + Plex.state().profile : "")
                color: "#b4b4bc"
                font.pixelSize: 24
            }
            Image {   // gold script title, drawn at 1.5x by tools/make_festive.qml; not loaded when the theme is off
                source: garland.active ? "../images/joyeux-noel.png" : ""
                width: implicitWidth / 1.5
                height: implicitHeight / 1.5
                x: Math.max((parent.width - width) / 2, serverName.x + serverName.width + 24)   // centred, never over a long server name
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 2
            }
            KeyHint {
                anchors.right: parent.right
                anchors.rightMargin: 40
                anchors.verticalCenter: parent.verticalCenter
                keys: [{ key: "green", text: "menu" }]
            }
        }

        delegate: FocusScope {
            id: row
            readonly property int rowIndex: index
            width: rowsView.width
            height: rid === "lib" ? page.libHeight : page.rowHeight

            Keys.onReturnPressed: {
                if (rowStatus === "")
                    page.open((page.lists[rid] || [])[list.currentIndex]);
                else if (rowStatus !== page.loadingText && rid === "lib")
                    page.reconnect();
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
                height: parent.height - 60
                focus: true
                visible: rowStatus === ""
                orientation: ListView.Horizontal
                spacing: 24
                model: rowItems
                delegate: rid === "lib" ? libTile : posterTile
                currentIndex: rowPos
                onCurrentIndexChanged: if (currentIndex >= 0) rows.setProperty(row.rowIndex, "rowPos", currentIndex)
                highlightRangeMode: ListView.ApplyRange
                preferredHighlightBegin: 0
                preferredHighlightEnd: width - 190
                highlightMoveDuration: 0
                highlightResizeDuration: 0
                boundsBehavior: Flickable.StopAtBounds
            }
        }
    }

    ItemMenu {
        id: itemMenu
        anchors.fill: parent
        stack: page.stack
        onChanged: page.refreshAfter()
    }

    // Account menu (library tile or nothing focused).
    Rectangle {
        id: menu
        property var entries: []
        property int sel: 0
        visible: false
        x: parent.width - width - 40
        y: 60
        width: 360
        height: entries.length * 64 + 16
        color: "#24242c"
        border.color: "#3a3a44"
        border.width: 2

        Column {
            x: 8
            y: 8
            Repeater {
                model: menu.entries
                Rectangle {
                    width: 344
                    height: 64
                    color: index === menu.sel ? "#E5A00D" : "#24242c"
                    Text {
                        anchors.centerIn: parent
                        text: modelData.label
                        color: index === menu.sel ? "black" : "white"
                        font.pixelSize: 24
                    }
                }
            }
        }

        // Swallows every key while open: Back closes the menu instead of popping.
        Keys.onPressed: {
            var k = event.key;
            event.accepted = true;
            if (k === Qt.Key_Up)
                menu.sel = Math.max(0, menu.sel - 1);
            else if (k === Qt.Key_Down)
                menu.sel = Math.min(menu.entries.length - 1, menu.sel + 1);
            else if (k === Qt.Key_Return || k === Qt.Key_Enter)
                menu.entries[menu.sel].run();
            else if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu || k === Qt.Key_M) {
                menu.visible = false;
                rowsView.forceActiveFocus();
            }
        }
    }

    // Rows are built and posters load under this cover; delegates exist so their images really start.
    Timer {
        id: settleTimer
        interval: 100
        repeat: true
        property int ticks: 0
        onTriggered: if (page.imgWait <= 0 || ++ticks >= 25) {   // shortcut: 2.5 s cap so one slow poster never blocks Home
            page.ready = true;
            stop();
            // Background sync of the Freebox copies once Home is shown, so menus know what is downloaded. Only for
            // users of the feature: the first Freebox OS access shows an authorization prompt on the TV.
            if (DiskRef.get() && DiskRef.get().available && Object.keys(Plex.state().downloads).length)
                DiskRef.get().list(function () {});
        }
    }
    Rectangle {
        anchors.fill: parent
        visible: !page.ready
        color: "#101014"
        Text {
            anchors.centerIn: parent
            text: page.loadingText
            color: "#b4b4bc"
            font.pixelSize: 28
        }
    }
}
