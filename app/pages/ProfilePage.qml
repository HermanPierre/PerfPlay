import QtQuick 2.7
import "../plex/Plex.js" as Plex

// "Qui regarde ?": Plex Home profile choice, with the profile PIN when it is protected.
FocusScope {
    id: page
    property var stack
    anchors.fill: parent

    property bool alive: true
    property var users: []
    property var chosen: null      // profile waiting for its PIN
    property string pin: ""
    property string message: "Chargement des profils…"

    Component.onDestruction: alive = false

    function load() {
        message = "Chargement des profils…";
        Plex.homeUsers(function (err, res) {
            if (!page || !page.alive)
                return;
            users = res || [];
            message = users.length ? "" : "Aucun profil trouvé.";
            if (!users.length)
                stack.clear("pages/LoginPage.qml"); // no Plex Home: carry on with the account itself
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
                return stack.clear("pages/LoginPage.qml"); // token set: LoginPage goes straight to the server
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
                border.width: current ? 5 : 0
                border.color: "#E5A00D"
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
                    anchors.margins: 6
                    source: modelData.thumb || ""
                    sourceSize { width: 140; height: 140 }
                    asynchronous: true
                    cache: true
                    smooth: false
                    fillMode: Image.PreserveAspectCrop
                    visible: status === Image.Ready
                }
            }
            Text {
                anchors { horizontalCenter: parent.horizontalCenter; top: avatar.bottom; topMargin: 14 }
                width: 190
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: modelData.title + (modelData.protected ? "  •  code" : "")
                color: current ? "white" : "#b4b4bc"
                font.pixelSize: 24
            }
        }
        Keys.onReturnPressed: if (currentIndex >= 0) page.choose(users[currentIndex])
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
                if (pin.length < 4)
                    pin += String(event.key - Qt.Key_0);
                if (pin.length === 4)
                    page.doSwitch(chosen, pin);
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
        anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 80 }
        text: message || (chosen ? "Tapez le code avec les touches numériques   ·   Retour = autre profil"
                                 : "OK = choisir")
        color: message ? "white" : "#6e6e78"
        font.pixelSize: 24
    }
}
