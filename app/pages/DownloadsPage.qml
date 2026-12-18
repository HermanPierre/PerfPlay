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
    property var resume: null       // {it, urls, path, off}: "Reprendre à" or "Lire depuis le début" before playing
    property int resumeSel: 0
    property var details: null      // yellow-key box of the highlighted copy: {conv, lang, why: [..], null while asking Plex}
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

    function start(it, urls, path, off) {
        resume = null;
        stack.push("pages/PlayerPage.qml", { item: it, localUrls: urls, localDir: path, offsetMs: off });
    }
    function hms(ms) {
        var t = Math.floor(ms / 1000), m = Math.floor(t / 60) % 60, r = t % 60;
        return Math.floor(t / 3600) + ":" + (m < 10 ? "0" : "") + m + ":" + (r < 10 ? "0" : "") + r;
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
                if (err) return;
                var off = parseInt(it.viewOffset) || 0;   // Plex position of a linked copy; a bare file has none
                if (off > 0) { self.resumeSel = 0; self.resume = { it: it, urls: urls, path: path, off: off }; }
                else self.start(it, urls, path, 0);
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

    // Why a copy is converted, from the item's streams (Plex.boxIssues); without the server only what the folder says.
    function showDetails(r) {
        var self = page, cv = DiskRef.get().convInfo(r.name);
        var d = { name: cv ? r.name.slice(0, cv.at) : r.name, conv: !!cv, lang: cv ? cv.lang : "", why: cv ? null : [] };
        details = d;
        if (!cv) return;
        var done = function (why) { if (self.alive && self.details === d) self.details = { name: d.name, conv: true, lang: d.lang, why: why }; };
        if (!r.ratingKey) return done([]);
        Plex.metadata(r.ratingKey, function (e, m) { done(e || !m ? [] : Plex.boxIssues(m, true)); });
    }
    function detailLines(d) {
        if (!d.conv)
            return [{ t: d.name, s: true }, { t: "Copie originale", b: true }, { t: "La Freebox lit ce fichier tel quel." },
                    { t: "•  Sous-titres : toujours au choix" }];
        var out = [{ t: d.name, s: true }, { t: "Version convertie pour la Freebox", b: true }];
        if (d.why === null) out.push({ t: "…" });
        else if (!d.why.length) out.push({ t: "La Freebox ne lit pas l'original tel quel." });
        else {
            out.push({ t: "Pourquoi :" });
            d.why.slice(0, 3).forEach(function (w) { out.push({ t: "•  " + w }); });
        }
        out.push({ t: "Plex a donc fait une copie" + (d.lang ? " en " + d.lang + " seulement" : "") + ", que la Freebox lit." }, { t: "Ce que ça change", b: true, gap: true },
                 { t: "•  Une seule langue : " + (d.lang ? d.lang + ", choisie" : "celle choisie") + " au téléchargement" }, { t: "•  Sous-titres : toujours au choix" });
        return out;
    }

    Keys.onPressed: {
        var k = event.key;
        if (resume) {
            if (k === Qt.Key_Up || k === Qt.Key_Down) resumeSel = 1 - resumeSel;
            else if (k === Qt.Key_Enter) start(resume.it, resume.urls, resume.path, resumeSel ? 0 : resume.off);
            else if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace) resume = null;
            event.accepted = true;
            return;
        }
        if (details) {   // any key closes it
            details = null;
            event.accepted = true;
            return;
        }
        // the box sends Key_Help for yellow
        if ((k === Qt.Key_Help || k === Qt.Key_Info || k === Qt.Key_I) && !confirm && rows.count && list.currentIndex >= 0) {
            var c = rows.get(list.currentIndex);
            showDetails({ name: c.name, ratingKey: c.ratingKey });
            event.accepted = true;
            return;
        }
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
        if (resume)
            start(resume.it, resume.urls, resume.path, resumeSel ? 0 : resume.off);
        else if (details)
            details = null;
        else if (confirm)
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
        keys: page.offline ? [{ key: "ok", text: "lire" }, { key: "yellow", text: "infos" }, { key: "back", text: "retour" }]
                           : [{ key: "ok", text: "lire" }, { key: "yellow", text: "infos" }, { key: "green", text: "supprimer" }, { key: "back", text: "retour" }]
    }

    ListView {
        id: list
        x: 60; y: 140; width: parent.width - 120; height: parent.height - y - 40
        spacing: 6
        clip: true
        focus: true
        boundsBehavior: Flickable.StopAtBounds
        keyNavigationEnabled: page.details === null && page.resume === null   // with the info box open, arrows reach the page and close it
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

    Rectangle {   // dims the list under the info box
        visible: page.details !== null
        anchors.fill: parent
        color: "#D0101014"
    }
    Rectangle {   // yellow key: why this copy is converted, in a few short lines
        visible: page.details !== null
        anchors.centerIn: parent
        width: Math.min(720, parent.width - 120); height: box.height + 56; radius: 8
        color: "#202026"; border.color: "#F2C200"; border.width: 2
        Column {
            id: box
            x: 32; y: 28; width: parent.width - 64
            spacing: 6
            Repeater {
                model: page.details ? page.detailLines(page.details) : []
                Text {
                    width: box.width
                    topPadding: modelData.gap ? 14 : 0
                    text: modelData.t
                    textFormat: Text.PlainText   // the language comes from the file's tags
                    wrapMode: Text.Wrap
                    font.pixelSize: modelData.b ? 28 : modelData.s ? 20 : 24; font.bold: !!modelData.b
                    color: modelData.b ? "white" : modelData.s ? "#9a9aa4" : "#d0d0d8"
                    elide: modelData.s ? Text.ElideRight : Text.ElideNone
                    maximumLineCount: modelData.s ? 1 : 3
                }
            }
        }
    }

    Rectangle {   // resume choice, styled like the Home menu
        visible: page.resume !== null
        anchors.centerIn: parent
        width: 520; height: 2 * 64 + 16
        color: "#24242c"; border.color: "#3a3a44"; border.width: 2
        Column {
            x: 8; y: 8
            Repeater {
                model: page.resume ? ["Reprendre à " + page.hms(page.resume.off), "Lire depuis le début"] : []
                Rectangle {
                    width: 504; height: 64
                    color: index === page.resumeSel ? "#E5A00D" : "#24242c"
                    Text {
                        anchors.centerIn: parent
                        text: modelData
                        color: index === page.resumeSel ? "black" : "white"
                        font.pixelSize: 24
                    }
                }
            }
        }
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
