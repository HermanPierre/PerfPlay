import QtQuick 2.7
import "../components"

// "Infos sur l'application" from the Home menu: what PerfPlay is for, and a QR code to the open-source repo. Back pops it.
FocusScope {
    id: page
    property var stack      // set by the PageStack

    anchors.fill: parent

    KeyHint {
        anchors { right: parent.right; rightMargin: 60; top: parent.top; topMargin: 48 }
        keys: [{ key: "back", text: "retour" }]
    }

    Column {
        x: 80; y: 60
        width: parent.width - 560
        spacing: 14

        Text { text: "PerfPlay"; color: "white"; font.pixelSize: 56; font.bold: true }
        Text { text: "Le lecteur Plex de la Freebox Player Révolution."; color: "#b4b4bc"; font.pixelSize: 26 }
        Item { width: 1; height: 16 }
        Text { text: "Son but : la performance."; color: "#E5A00D"; font.pixelSize: 32; font.bold: true }
        Text { text: "Performance, performance, performance."; color: "white"; font.pixelSize: 32; font.bold: true }
        Item { width: 1; height: 8 }
        Repeater {
            model: ["Zéro animation : chaque touche répond tout de suite.",
                    "La vidéo est lue telle quelle dès que la Freebox sait la lire.",
                    "Les fichiers téléchargés sur la Freebox se lisent même sans Plex."]
            Text { width: parent.width; text: "•  " + modelData; color: "white"; font.pixelSize: 24; wrapMode: Text.WordWrap }
        }
    }

    Column {
        x: parent.width - 440; y: 150
        width: 360
        spacing: 12

        Rectangle {   // white quiet zone: phones read the code against it
            width: 280; height: 280
            anchors.horizontalCenter: parent.horizontalCenter
            color: "white"
            Image { anchors.centerIn: parent; source: "../images/qr-repo.png"; smooth: false }
        }
        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: "github.com/HermanPierre/PerfPlay"; color: "#b4b4bc"; font.pixelSize: 20 }
        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: "Open source"; color: "white"; font.pixelSize: 26; font.bold: true }
        Text {
            width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.WordWrap
            text: "Le code est public. Une idée, un bug ? Modifiez-le et proposez une pull request."
            color: "white"; font.pixelSize: 22
        }
    }
}
