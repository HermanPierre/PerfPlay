import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex
import "../plex/DiskRef.js" as DiskRef

// "Qui regarde ?": Plex Home profile choice, with the profile PIN when it is protected.
FocusScope {
    id: page
    property var stack
    readonly property string serverId: (Plex.state().server || {}).machineIdentifier || ""   // before switchUser clears it
    anchors.fill: parent

    property bool alive: true
    property var users: []
    property var chosen: null      // profile waiting for its PIN
    property string pin: ""
    property string message: "Chargement des profils…"
    property bool failed: false    // plex.tv error: OK retries, green logs out (a revoked token must not trap the app)
    // plex.tv or the network down (not a refusal): the Freebox copies play without Plex. Only then: the disk is shared
    // by the household and a restricted profile must not reach the others' copies while Plex answers.
    property bool offline: false
    property int failSel: 0        // offline buttons: 0 Réessayer, 1 the Freebox copies

    Component.onDestruction: alive = false

    function load() {
        failed = false;
        offline = false;
        failSel = 0;
        message = "Chargement des profils…";
        Plex.homeUsers(function (err, res) {
            if (!page || !page.alive)
                return;
            users = res || [];
            var st = Plex.state();
            // plex.tv failed: never reopen the last (maybe PIN-protected) profile, or the account token when plex.tv did
            // not answer (Plex Home may exist since). Only 400/404 means "no Plex Home" (LoginPage). An interrupted switch
            // is covered by st.profile (switchUser saves a non-empty name with the token). A saved profile with fewer
            // than 2 users in the answer is no Plex Home answer either: fail closed.
            if (!err && st.profile && users.length < 2) err = "Liste des profils vide.";
            if (err && (st.profile || !/introuvable|code 400/.test(String(err)))) {
                failed = true;
                offline = Plex.unreachable(err) && !!DiskRef.get() && DiskRef.get().available;
                return message = "Impossible de charger les profils.\n" + err;
            }
            message = "";
            // No Plex Home (or plex.tv unreachable on an account that never used a profile): carry on with the account.
            if (users.length < 2)
                return stack.clear(st.server ? "pages/HomePage.qml" : "pages/LoginPage.qml");
            list.forceActiveFocus();
        });
    }

    function choose(u) {
        if (u.protected) {
            chosen = u;
            pin = "";
            message = "";
            pinPad.forceActiveFocus();
        } else {
            doSwitch(u, "");
        }
    }

    function doSwitch(u, code) {
        message = "Connexion au profil " + u.title + "…";
        Plex.switchUser(u.uuid, code, function (err) {
            if (!page || !page.alive)
                return;
            if (!err)
                // token set: LoginPage reconnects to the server in use before the switch, without asking
                return stack.clear("pages/LoginPage.qml", { preferServer: serverId });
            pin = "";
            message = err === "PIN" ? "Code incorrect, réessayez." : err;
            if (!chosen)
                list.forceActiveFocus();
        });
    }

    Component.onCompleted: load()

    Text {
        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: 90 }
        text: chosen ? "Code de " + chosen.title : "Qui regarde ?"
        color: "white"
        font.pixelSize: 48
    }

    ListView {
        id: list
        visible: !chosen
        focus: true
        orientation: ListView.Horizontal
        anchors.centerIn: parent
        width: Math.min(count, 5) * 200
        height: 240
        spacing: 0
        model: users
        boundsBehavior: Flickable.StopAtBounds
        highlightMoveDuration: 0
        keyNavigationWraps: false
        delegate: Item {
            width: 200
            height: 240
            property bool current: ListView.isCurrentItem && list.activeFocus

            Rectangle {
                id: avatar
                anchors.horizontalCenter: parent.horizontalCenter
                width: 150; height: 150; radius: 75
                color: "#2a2a32"
                Text {
                    anchors.centerIn: parent
                    text: (modelData.title || "?").charAt(0).toUpperCase()
                    color: "#b4b4bc"
                    font.pixelSize: 64
                    visible: img.status !== Image.Ready
                }
                Image {
                    id: img
                    anchors.fill: parent
                    source: modelData.thumb || ""
                    sourceSize { width: 150; height: 150 }
                    asynchronous: true
                    cache: true
                    smooth: false
                    fillMode: Image.PreserveAspectCrop
                    visible: status === Image.Ready
                }
                Image {   // rounds the square picture (page colour outside the disc)
                    anchors.fill: parent
                    source: "../images/avatar-mask.png"
                    visible: img.visible
                }
                Rectangle {   // focus ring
                    visible: current
                    anchors.fill: parent
                    anchors.margins: -8
                    radius: width / 2
                    color: "transparent"
                    border.width: 4
                    border.color: "white"
                    antialiasing: true
                }
            }
            Text {
                anchors { horizontalCenter: parent.horizontalCenter; top: avatar.bottom; topMargin: 14 }
                width: 190
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap   // long names go to the next line, never "…"
                text: modelData.title
                color: current ? "white" : "#b4b4bc"
                font.pixelSize: 24
            }
        }
        Keys.onReturnPressed: if (offline && failSel) stack.push("pages/DownloadsPage.qml", { offline: true });
                              else if (failed) page.load(); else if (currentIndex >= 0) page.choose(users[currentIndex])
        Keys.onUpPressed: failSel = 0
        Keys.onDownPressed: if (offline) failSel = 1
        Keys.onMenuPressed: if (failed) { Plex.logout(); stack.clear("pages/LoginPage.qml"); }
    }

    // Plex unreachable: retry, or the copies on the Freebox disk (DownloadsPage offline: bare files, no Plex request).
    Column {
        visible: page.offline
        anchors.centerIn: parent
        spacing: 16
        Repeater {
            model: ["Réessayer", "Voir les fichiers téléchargés sur la Freebox"]
            Rectangle {
                width: 720; height: 72; radius: 6
                color: index === page.failSel ? "#E5A00D" : "#26262C"
                Text {
                    anchors.centerIn: parent
                    text: modelData
                    color: index === page.failSel ? "black" : "white"
                    font.pixelSize: 30
                }
            }
        }
    }

    // 4-digit profile PIN, typed with the remote's number keys.
    FocusScope {
        id: pinPad
        visible: !!chosen
        anchors.centerIn: parent
        width: 4 * 90; height: 110

        Row {
            anchors.centerIn: parent
            spacing: 20
            Repeater {
                model: 4
                Rectangle {
                    width: 70; height: 90; radius: 8
                    color: "#2a2a32"
                    border.width: index === pin.length ? 3 : 0
                    border.color: "#E5A00D"
                    Text {
                        anchors.centerIn: parent
                        text: index < pin.length ? "•" : ""
                        color: "white"
                        font.pixelSize: 56
                    }
                }
            }
        }

        Keys.onPressed: {
            if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9) {
                if (pin.length < 4) {   // a 4th digit sends once: extra digits while plex.tv answers are ignored
                    pin += String(event.key - Qt.Key_0);
                    if (pin.length === 4)
                        page.doSwitch(chosen, pin);
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace) {
                pin = pin.slice(0, -1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Back || event.key === Qt.Key_Escape) {
                chosen = null; // back to the profile list, not out of the page
                message = "";
                list.forceActiveFocus();
                event.accepted = true;
            }
        }
    }

    Text {
        visible: message !== ""
        anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: failed ? 130 : 80 }
        horizontalAlignment: Text.AlignHCenter
        text: message
        color: "white"
        font.pixelSize: 24
    }
    KeyHint {
        visible: message === "" || failed
        anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 80 }
        keys: offline ? [{ key: "green", text: "changer de compte" }]
              : failed ? [{ key: "ok", text: "réessayer" }, { key: "green", text: "changer de compte" }]
              : chosen ? [{ key: "digits", text: "taper le code" }, { key: "back", text: "autre profil" }]
                       : [{ key: "ok", text: "choisir" }]
    }
}
