import QtQuick 2.7
import "festive.js" as Season

// Christmas garland hung along the top edge: plain Rectangles built once, nothing moves.
// Active from Dec 15 to Jan 1 (box date) or after the 2512 easter egg (toggle()); nothing is created when off.
// Drop-in: Festive { anchors { left: parent.left; right: parent.right; top: parent.top } }
Loader {
    id: root
    height: 24
    active: Season.on()

    function toggle() {
        active = Season.toggle();
    }

    sourceComponent: Item {
        id: garland
        readonly property int swags: Math.max(1, Math.round(root.width / 112))
        readonly property real w: root.width / swags
        readonly property real sag: 7
        readonly property real r: (w * w / 4 + sag * sag) / (2 * sag)   // circle through both hooks and the low point

        Repeater {
            model: garland.swags
            Item {
                id: swag
                readonly property int swagIndex: index
                x: index * garland.w
                width: garland.w
                height: root.height

                // Wire: bottom arc of a circle outline, the rest clipped away.
                Item {
                    width: parent.width
                    height: garland.sag + 2
                    clip: true
                    Rectangle {
                        x: parent.width / 2 - garland.r
                        y: parent.height - width
                        width: 2 * garland.r
                        height: width
                        radius: garland.r
                        color: "transparent"
                        border.width: 2
                        border.color: "#2E6B3E"
                    }
                }

                Repeater {
                    model: 3
                    Item {
                        readonly property real dx: (index - 1) * garland.w / 4
                        readonly property color c: ["#E2231A", "#F2C200", "#2BA84A", "#1F6FD6"][(swag.swagIndex * 3 + index) % 4]
                        x: swag.width / 2 + dx
                        y: garland.sag + 1 - garland.r + Math.sqrt(garland.r * garland.r - dx * dx)

                        Rectangle {   // glow, two soft rings centered on the bulb
                            x: -8
                            y: 0
                            width: 16
                            height: 16
                            radius: 8
                            color: Qt.rgba(parent.c.r, parent.c.g, parent.c.b, 0.10)
                        }
                        Rectangle {
                            x: -5.5
                            y: 2.5
                            width: 11
                            height: 11
                            radius: 5.5
                            color: Qt.rgba(parent.c.r, parent.c.g, parent.c.b, 0.18)
                        }
                        Rectangle {   // socket
                            x: -2.5
                            y: -1
                            width: 5
                            height: 4
                            radius: 1
                            color: "#1F4A2B"
                        }
                        Rectangle {   // bulb
                            x: -3.5
                            y: 3
                            width: 7
                            height: 10
                            radius: 3.5
                            color: parent.c
                        }
                        Rectangle {   // glass highlight
                            x: -2
                            y: 4.5
                            width: 2
                            height: 3
                            radius: 1
                            color: "#8CFFFFFF"
                        }
                    }
                }
            }
        }
    }
}
