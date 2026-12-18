import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef

// PIN login (plex.tv/link), then server choice and connection.
FocusScope {
    id: page
    property var stack
    anchors.fill: parent

    property bool alive: true
    property int step: 0          // bumped by every request: answers of an older step are dropped
    property string phase: "wait" // wait | pin | list | error
    property string message: ""
    property var hint: []          // KeyHint keys
    property string code: ""
    property var pinId
    property real expiresAt: 0
    property var servers: []
    property var retry
    property bool canPickOther: false
    property string preferServer: ""   // machineIdentifier to reconnect to without asking (profile switch)
    property bool offline: false   // error because plex.tv or the server cannot be reached: offer the Freebox copies
    property int failSel: 0        // offline buttons: 0 Réessayer, 1 the Freebox copies

    function guard(fn) {
        var s = ++step;
        return function (err, res) {
            // page is null once destroyed
            if (page && page.alive && s === page.step)
                fn(err, res);
        };
    }

    function wait(msg) {
        phase = "wait";
        message = msg;
        hint = [];
    }

    function fail(msg, again, other) {
        retry = again;
        canPickOther = !!other;
        message = msg;
        // Not on a refusal: the disk is shared and a restricted profile must not reach the others' copies while Plex answers.
        offline = /injoignable|ne répond pas|joindre le serveur|code 5\d\d/.test(msg) && !!DiskRef.get() && DiskRef.get().available;
        failSel = 0;
        hint = (offline ? [] : [{ key: "ok", text: "réessayer" }]).concat(other ? [{ key: "back", text: "autre serveur" }] : [],
            Plex.state().userToken ? [{ key: "green", text: "changer de compte" }] : []);
        phase = "error";
    }

    function newPin() {
        poll.stop();
        wait("Création du code…");
        Plex.createPin(guard(function (err, pin) {
            if (err)
                return fail("Impossible de joindre plex.tv.\n" + err, newPin);
            pinId = pin.id;
            code = pin.code;
            // shortcut: 300 s if Plex.js drops expiresIn; checkPin's 404 still renews the code
            expiresAt = Date.now() + (pin.expiresIn || 300) * 1000;
            phase = "pin";
            hint = [];
            poll.start();
        }));
    }

    function findServers() {
        wait("Recherche de vos serveurs…");
        Plex.listServers(guard(function (err, list) {
            if (err)
                return fail("Impossible de récupérer vos serveurs.\n" + err, findServers);
            servers = list || [];
            for (var i = 0; i < servers.length; ++i)
                if (preferServer && servers[i].machineIdentifier === preferServer)
                    return connectTo(i);
            if (!servers.length)
                fail("Aucun serveur Plex n'est associé à ce compte.", findServers);
            else if (servers.length === 1)
                connectTo(0);
            else
                showList();
        }));
    }

    // A fresh login on a Plex Home account asks "Qui regarde ?" first.
    function checkProfiles() {
        wait("Recherche des profils…");
        Plex.homeUsers(guard(function (err, users) {
            // 400/404 = account without Plex Home; any other error must not read as "no profiles" (admin PIN skipped)
            if (err && !/introuvable|code 400/.test(String(err)))
                return fail("Impossible de charger les profils.\n" + err, checkProfiles);
            if ((users || []).length > 1)
                stack.clear("pages/ProfilePage.qml");
            else
                findServers();
        }));
    }

    function showList() {
        phase = "list";
        hint = [{ key: "ok", text: "se connecter" }];
    }

    function connectTo(i) {
        var s = servers[i];
        wait("Connexion à " + s.name + "…");
        Plex.connect(s, guard(function (err) {
            if (err)
                fail("Connexion à " + s.name + " impossible.\n" + err, function () { connectTo(i); }, servers.length > 1);
            else
                stack.clear("pages/HomePage.qml");
        }));
    }

    Timer {
        id: poll
        interval: 2000
        onTriggered: {
            if (Date.now() > expiresAt)
                return newPin();
            Plex.checkPin(pinId, guard(function (err, token) {
                if (err && /404|410|expiré/.test(String(err)))   // Plex.js turns 404 into "Ce code a expiré…"
                    newPin();
                else if (err)
                    fail("Impossible de vérifier le code.\n" + err, newPin);
                else if (token)
                    checkProfiles();
                else
                    poll.start();
            }));
        }
    }

    Keys.onPressed: {
        var k = event.key, ok = k === Qt.Key_Return || k === Qt.Key_Enter;
        event.accepted = true;
        if (phase === "list" && k === Qt.Key_Up)
            list.decrementCurrentIndex();
        else if (phase === "list" && k === Qt.Key_Down)
            list.incrementCurrentIndex();
        else if (phase === "list" && ok)
            connectTo(list.currentIndex);
        else if (phase === "error" && offline && (k === Qt.Key_Up || k === Qt.Key_Down))
            failSel = k === Qt.Key_Down ? 1 : 0;
        else if (phase === "error" && ok && offline && failSel)
            stack.push("pages/DownloadsPage.qml", { offline: true });
        else if (phase === "error" && ok)
            retry();
        else if (phase === "error" && canPickOther && (k === Qt.Key_Back || k === Qt.Key_Escape || k === Qt.Key_Backspace))
            showList();
        else if (phase === "error" && k === Qt.Key_Menu && Plex.state().userToken) {
            Plex.logout();
            newPin();
        } else
            event.accepted = false;
    }

    Component.onCompleted: Plex.state().userToken ? findServers() : newPin()
    Component.onDestruction: {
        alive = false;
        poll.stop();
    }

    Column {
        anchors.centerIn: parent
        width: parent.width - 80
        spacing: 40

        Text {
            width: parent.width
            text: phase === "pin" ? "Sur votre téléphone ou ordinateur, allez sur plex.tv/link et entrez ce code"
                : phase === "list" ? "Choisissez votre serveur Plex" : message
            color: "white"
            font.pixelSize: 32
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
        }

        Text {
            visible: phase === "pin"
            anchors.horizontalCenter: parent.horizontalCenter
            text: code
            color: "white"
            font.pixelSize: 120
            font.bold: true
            font.letterSpacing: 24
        }

        ListView {
            id: list
            visible: phase === "list"
            width: 600
            height: Math.min(count, 5) * 80
            anchors.horizontalCenter: parent.horizontalCenter
            clip: true
            spacing: 8
            model: servers
            boundsBehavior: Flickable.StopAtBounds
            highlightMoveDuration: 0
            delegate: Rectangle {
                id: row
                width: 600
                height: 72
                radius: 6
                color: row.ListView.isCurrentItem ? "#E5A00D" : "#26262C"
                Text {
                    anchors.centerIn: parent
                    width: parent.width - 40
                    text: modelData.name
                    color: row.ListView.isCurrentItem ? "black" : "white"
                    font.pixelSize: 30
                    elide: Text.ElideRight
                    horizontalAlignment: Text.AlignHCenter
                }
            }
        }

        // Plex unreachable: retry, or the copies on the Freebox disk (DownloadsPage offline: bare files, no Plex request).
        Column {
            visible: phase === "error" && offline
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 16
            Repeater {
                model: ["Réessayer", "Voir les fichiers téléchargés sur la Freebox"]
                Rectangle {
                    width: 720; height: 72; radius: 6
                    color: index === failSel ? "#E5A00D" : "#26262C"
                    Text {
                        anchors.centerIn: parent
                        text: modelData
                        color: index === failSel ? "black" : "white"
                        font.pixelSize: 30
                    }
                }
            }
        }

        KeyHint {
            visible: hint.length > 0
            anchors.horizontalCenter: parent.horizontalCenter
            keys: hint
        }
    }
}
