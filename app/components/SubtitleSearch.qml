import QtQuick 2.7
import QtQuick.Window 2.2
import "../plex/Plex.js" as Plex
import "../plex/SubtitleSearch.js" as Subs

// Online subtitles (Plex's "Rechercher des sous-titres"), hidden until open(item). Left/Right: language,
// Up/Down: result, OK: download it and select it, Back: close. On success: done(reloaded item
// with the new subtitle selected server-side and in its Stream flags).
Item {
    id: root

    signal done(var item)

    property bool alive: true
    property var item: ({})
    property var results: []
    property int lang: 0            // index in Subs.LANGS
    property string message: ""
    property bool bad: false        // message is an error
    property bool busy: false       // a download is running: only Back works
    property var before: []         // subtitle stream ids before the download
    property int tries: 0
    property int gen: 0             // bumped on every new request and on close: late answers are dropped
    property Item prev: null

    visible: false
    Component.onDestruction: alive = false

    function open(it) {
        item = it;
        lang = Subs.lastLang;
        prev = Window.activeFocusItem;
        visible = true;
        forceActiveFocus();
        search();
    }

    function close() {
        gen++;
        busy = false;
        debounce.stop();
        poll.stop();
        visible = false;
        focus = false;   // else a FocusScope page hands its active focus straight back here and this hidden overlay eats every key
        if (prev) prev.forceActiveFocus();
        else if (parent) parent.forceActiveFocus();
        prev = null;
    }

    function say(text, isError) {
        message = text;
        bad = !!isError;
    }

    function fail(err) {
        busy = false;
        say(String(err), true);
    }

    function title() {
        var it = item, two = function (n) { n = parseInt(n) || 0; return (n < 10 ? "0" : "") + n; };
        return it.type === "episode" ? (it.grandparentTitle || "") + " · S" + two(it.parentIndex) + "E" + two(it.index)
                                       + " · " + (it.title || "") : it.title || "";
    }

    // Left/Right: the old results go at once, the search waits for the remote to settle.
    function setLang(step) {
        var n = Subs.LANGS.length;
        lang = (lang + step + n) % n;
        gen++;
        results = [];
        say("Recherche…");
        debounce.restart();
    }

    function search() {
        var self = root, g = ++gen;
        Subs.lastLang = lang;
        results = [];
        say("Recherche…");
        Subs.search(item.ratingKey, Subs.LANGS[lang].code, function (err, list) {
            if (!self.alive || g !== self.gen) return;
            if (err) return self.fail(err);
            self.results = list;
            self.say(list.length ? "" : "Aucun sous-titre trouvé");
            resultList.currentIndex = 0;
        });
    }

    function fetch(s) {
        var self = root, g = ++gen;
        busy = true;
        say("Téléchargement…");
        Plex.metadata(item.ratingKey, function (err, m) {   // fresh ids: the page's item misses subtitles installed since it loaded
            if (!self.alive || g !== self.gen) return;
            if (err || !m) return self.fail(err || "vide");
            self.before = Subs.subtitleIds(m);
            Subs.download(self.item.ratingKey, s, function (err2) {
                if (!self.alive || g !== self.gen) return;
                if (err2) return self.fail(err2);
                self.tries = 0;
                poll.start();
            });
        });
    }

    // One metadata read at a time (poll does not repeat): the server adds the stream a moment after the PUT.
    function check() {
        var self = root, g = gen;
        Plex.metadata(item.ratingKey, function (err, m) {
            if (!self.alive || g !== self.gen) return;
            var s = !err && Subs.added(m, self.before);
            if (s) return self.select(m, s);
            if (++self.tries < 15) return poll.start();
            self.fail(err || "Le serveur n'a pas encore ajouté ces sous-titres. Réessayez dans un instant.");
        });
    }

    function select(m, s) {
        var self = root, g = gen;
        Plex.selectStreams(Plex.firstPart(m).id, undefined, s.id, function (err) {
            if (!self.alive || g !== self.gen) return;
            if (err) return self.fail(err);
            Plex.partStreams(m).forEach(function (x) { if (x.streamType == 3) x.selected = x === s; });
            self.close();   // first: done() handlers may move the focus
            self.done(m);
        });
    }

    // Swallows every key while open so nothing reaches the page (Back must not pop it).
    Keys.onPressed: {
        var k = event.key;
        event.accepted = true;
        if (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace)
            close();
        else if (busy)
            return;
        else if (k === Qt.Key_Left || k === Qt.Key_Right)
            setLang(k === Qt.Key_Left ? -1 : 1);
        else if (k === Qt.Key_Up)
            resultList.decrementCurrentIndex();
        else if (k === Qt.Key_Down)
            resultList.incrementCurrentIndex();
        else if ((k === Qt.Key_Return || k === Qt.Key_Enter) && results.length)
            fetch(results[resultList.currentIndex]);
    }

    Timer {
        id: debounce
        interval: 400
        onTriggered: root.search()
    }

    Timer {
        id: poll
        interval: 1000
        onTriggered: root.check()
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(820, root.width - 80)
        height: Math.min(600, root.height - 60)
        radius: 8
        color: "#202026"
        border.color: "#E5A00D"
        border.width: 2

        Text {
            x: 30; y: 20; width: parent.width - 60
            text: "Sous-titres en ligne"
            color: "white"; font.pixelSize: 28; font.bold: true
        }
        Text {
            x: 30; y: 60; width: parent.width - 60
            text: root.title()
            textFormat: Text.PlainText
            color: "#b4b4bc"; font.pixelSize: 24
            elide: Text.ElideRight
        }

        Rectangle {
            id: langRow
            x: 20; y: 104; width: parent.width - 40; height: 56
            radius: 6
            color: "#3A3A40"
            Text {
                x: 20; anchors.verticalCenter: parent.verticalCenter
                text: "‹"; color: "#E5A00D"; font.pixelSize: 36; font.bold: true
            }
            Text {
                anchors.centerIn: parent
                text: Subs.LANGS[root.lang].label
                color: "white"; font.pixelSize: 26; font.bold: true
            }
            Text {
                anchors { right: parent.right; rightMargin: 20; verticalCenter: parent.verticalCenter }
                text: "›"; color: "#E5A00D"; font.pixelSize: 36; font.bold: true
            }
        }

        ListView {
            id: resultList
            x: 20; y: langRow.y + langRow.height + 14; width: parent.width - 40
            height: parent.height - y - 66
            clip: true
            spacing: 6
            model: root.results
            interactive: false
            highlightMoveDuration: 0
            highlightResizeDuration: 0
            delegate: Rectangle {
                id: cell
                property bool hot: ListView.isCurrentItem && !root.busy
                property color dim: hot ? "#101014" : "#b4b4bc"
                width: ListView.view.width; height: 70; radius: 6
                color: hot ? "#E5A00D" : "#3A3A40"
                Text {
                    x: 20; y: 7; width: parent.width - 40
                    text: modelData.title || modelData.displayTitle || modelData.language || "?"
                    textFormat: Text.PlainText   // provider text: rich text would let the box fetch any <img> URL
                    color: cell.hot ? "#101014" : "white"; font.pixelSize: 24
                    elide: Text.ElideRight
                }
                Row {
                    x: 20; y: 40; spacing: 12
                    Text {
                        text: modelData.providerTitle || ""
                        textFormat: Text.PlainText
                        color: cell.dim; font.pixelSize: 20
                    }
                    Rectangle {
                        visible: !!modelData.hearingImpaired
                        width: hi.width + 14; height: 24; radius: 4
                        color: "transparent"
                        border.color: cell.dim; border.width: 1
                        Text {
                            id: hi
                            anchors.centerIn: parent
                            text: "malentendants"
                            color: cell.dim; font.pixelSize: 16
                        }
                    }
                }
            }
        }

        // Search states take the empty list's place; download states go on the bottom line.
        Text {
            visible: !root.results.length
            anchors.centerIn: resultList
            width: resultList.width - 40
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: root.message
            color: root.bad ? "#FF5A5A" : "#b4b4bc"; font.pixelSize: 26
        }
        Text {
            visible: root.results.length > 0
            x: 30; width: hint.x - 50; anchors.verticalCenter: hint.verticalCenter
            text: root.message
            color: root.bad ? "#FF5A5A" : "#b4b4bc"; font.pixelSize: 22
            elide: Text.ElideRight
        }
        KeyHint {
            id: hint
            anchors { right: parent.right; rightMargin: 30; bottom: parent.bottom; bottomMargin: 22 }
            keys: root.busy ? [{ key: "back", text: "fermer" }]
                  : [{ key: "leftright", text: "langue" }, { key: "ok", text: "télécharger" }, { key: "back", text: "fermer" }]
        }
    }
}
