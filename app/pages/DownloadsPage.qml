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
    property var confirm: null      // copy of the row waiting for "OK = supprimer"
    property bool opening: false    // a second OK before PlayerPage shows up would push a second player
    // Opened from a "Plex unreachable" screen: copies play as bare files without asking Plex, no thumbnail (no ratingKey,
    // so no request to a server that does not answer), no deletion (nothing can check what the profile may see).
    property bool offline: false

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
            if (err) { rows.clear(); self.message = "Erreur : " + err + "\nOK = réessayer"; return; }   // no stale row under the message: OK retries
            var i = list.currentIndex;
            rows.clear();
            items.forEach(function (x) { if (self.offline) x.ratingKey = ""; rows.append(x); });
            list.currentIndex = Math.min(Math.max(i, 0), rows.count - 1);
            self.downloading = items.some(function (x) { return x.info !== "" && x.info.indexOf("Erreur") !== 0; });
            self.message = items.length ? "" : "Aucun téléchargement.\nTouche verte sur un film ou un épisode : « Télécharger sur la Freebox ».";
        });
    }

    // cb(item or null = refused) for a plain {name, ratingKey}. A copy linked to its Plex item plays with the item's metadata
    // (episode strip, next episode, progress sent to Plex); without it (old folder, other server, no internet) as a bare
    // file, except under a Plex Home profile: the disk is shared and only the server knows what this profile may see.
    // shortcut: no admin flag is saved, so the admin profile also needs the server here; save it from ProfilePage if that matters.
    function resolve(x, cb) {
        if (offline) return cb({ title: x.name, type: "local" });
        var bare = Plex.state().profile ? null : { title: x.name, type: "local" };
        var open = function (key) {
            if (!key) return cb(bare);
            Plex.metadata(key, function (e, m) { cb(!e && m && m.ratingKey ? m : bare); });
        };
        if (x.ratingKey) open(x.ratingKey); else Plex.findEpisode(x.name, function (e, key) { open(key); });   // folder from before the [tag]
    }

    function play(x) {
        if (opening) return;
        var self = page, path = x.path;   // x is a model row: the 5 s refresh may replace it
        opening = true;
        message = "Ouverture…";
        resolve({ name: x.name, ratingKey: x.ratingKey }, function (it) {
            if (!self.alive) return;
            if (!it) { self.opening = false; self.message = "Ce profil n'a pas accès à ce titre."; return; }
            DiskRef.get().urls(path, function (err, urls) {
                if (!self.alive) return;
                self.opening = false;
                self.message = err ? "Erreur : " + err : "";
                if (!err) self.stack.push("pages/PlayerPage.qml", { item: it, localUrls: urls });
            });
        });
    }

    // Hidden under the player it must not poll Freebox OS; activated() reloads when the page is back on top.
    Timer { interval: 5000; repeat: true; running: page.downloading && page.visible; onTriggered: page.load() }

    function remove(x) {
        var self = page;
        confirm = null;
        message = "Suppression…";
        var go = function (ok) {
            if (!self.alive) return;
            if (!ok) { self.message = "Ce profil n'a pas accès à ce titre."; return; }
            DiskRef.get().remove(x, function (err) {
                if (!self.alive) return;
                if (err) { self.message = "Erreur : " + err; return; }
                removeTimer.start();   // Freebox OS deletes in the background
            });
        };
        if (Plex.state().profile) resolve(x, go); else go(true);   // a profile only deletes what it may see
    }
    Timer { id: removeTimer; interval: 1500; onTriggered: page.load() }

    Keys.onPressed: {
        var k = event.key;
        if (confirm) {
            if (k === Qt.Key_Enter) remove(confirm);
            else if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace || k === Qt.Key_Menu) confirm = null;
            else return;
            event.accepted = true;
        } else if (!offline && (k === Qt.Key_Menu || k === Qt.Key_M) && rows.count && list.currentIndex >= 0) {
            var r = rows.get(list.currentIndex);   // copied: rows.clear() in the 5 s refresh empties a rows.get() proxy
            confirm = { name: r.name, path: r.path, tag: r.tag, taskId: r.taskId, ratingKey: r.ratingKey };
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
        text: page.offline ? "Téléchargements — mode hors ligne" : "Téléchargements"
        color: "white"; font.pixelSize: 40; font.bold: true
    }
    Text {
        x: 60; y: 92
        text: page.space
        color: "#b4b4bc"; font.pixelSize: 22
    }
    KeyHint {
        anchors { right: parent.right; rightMargin: 60; top: parent.top; topMargin: 48 }
        keys: page.offline ? [{ key: "ok", text: "lire" }, { key: "back", text: "retour" }]
                           : [{ key: "ok", text: "lire" }, { key: "green", text: "supprimer" }, { key: "back", text: "retour" }]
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
            id: row
            property bool hot: ListView.isCurrentItem && list.activeFocus
            // "Show - S01E02 - Title" (title() in Disk.qml): the show on top, the episode under it
            property var cv: DiskRef.get() ? DiskRef.get().convInfo(name) : null   // converted copy: its audio language
            property string bare: cv ? name.slice(0, cv.at) : name
            property var ep: bare.match(/^(.*) - (S\d+E\d+) - (.*)$/)
            width: list.width; height: 112; radius: 6
            color: hot ? "#E5A00D" : "transparent"
            Rectangle {   // episode still or film poster; the server only sends it if this profile may see the title
                id: thumb
                x: 12; width: 160; height: 90; anchors.verticalCenter: parent.verticalCenter
                color: "#1A1A20"
                Image {
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectFit
                    source: ratingKey ? Plex.imageUrl("/library/metadata/" + ratingKey + "/thumb", 160, 90) : ""
                    sourceSize.width: 160
                    sourceSize.height: 90
                    asynchronous: true
                    cache: true
                    smooth: false
                }
            }
            Column {
                anchors { left: thumb.right; leftMargin: 20; right: parent.right; rightMargin: 20; verticalCenter: parent.verticalCenter }
                spacing: 4
                Text {
                    width: parent.width
                    text: row.ep ? row.ep[1] : row.bare
                    font.pixelSize: 26; font.bold: true; elide: Text.ElideRight
                    textFormat: Text.PlainText
                    color: row.hot ? "#101014" : "white"
                }
                Text {
                    visible: !!row.ep
                    width: parent.width
                    text: row.ep ? row.ep[2] + "  ·  " + row.ep[3] : ""
                    font.pixelSize: 22; elide: Text.ElideRight
                    textFormat: Text.PlainText
                    color: row.hot ? "#101014" : "#d0d0d8"
                }
                Text {
                    width: parent.width
                    text: (info === "" ? "Prêt" : info) + (bytes > 0 ? "  ·  " + DiskRef.get().sizeText(bytes) : "")
                          + (row.cv && row.cv.lang ? "  ·  Audio : " + row.cv.lang : "")
                    font.pixelSize: 20; elide: Text.ElideRight
                    color: row.hot ? "#101014" : info === "" ? "#2BA84A" : "#b4b4bc"
                }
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
