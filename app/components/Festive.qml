import QtQuick 2.7
import "festive.js" as Season

// Christmas garland along the top edge: two pre-rendered bitmaps (tools/make_festive.qml), swapped every second so
// a few stars catch the light. No animation: one slow Timer, running only while the garland is shown, on screen
// (twinkle) and the app active. Active from Dec 15 to Jan 1 (box date) or after the 2512 easter egg (toggle());
// nothing is created or loaded when off.
// Drop-in: Festive { width: parent.width }
Loader {
    id: root
    property bool twinkle: true   // false while the garland is scrolled out of view: no repaint for nothing
    height: 28
    active: Season.on()

    function toggle() {
        active = Season.toggle();
    }

    sourceComponent: Item {
        id: garland
        property bool lit: false
        // Drawn at 1.5x: shown at 1/1.5 here, 1:1 on a 1080p screen.
        Image {
            width: root.width
            height: root.height
            source: "../images/garland-a.png"
            visible: !garland.lit
        }
        Image {
            width: root.width
            height: root.height
            source: "../images/garland-b.png"
            visible: garland.lit
        }
        Timer {
            interval: 1000
            repeat: true
            running: root.twinkle && root.visible && Qt.application.active
            onTriggered: garland.lit = !garland.lit
        }
    }
}
