import QtQuick 2.7
import QtTest 1.0
import "../app/components"

// Green menu closed after its tile was destroyed (Search results or Home row rebuilt meanwhile): the remote must land
// on the page's grid again, not inside the hidden menu.
TestCase {
    name: "ItemMenu"
    width: 600
    height: 400
    when: windowShown

    FocusScope {
        id: page
        anchors.fill: parent
        ListView {
            id: grid
            anchors.fill: parent
            model: 3
            delegate: Rectangle { width: 100; height: 40; focus: true }
        }
        ItemMenu { id: menu; anchors.fill: parent }
    }

    function test_focus_back_to_grid_when_tile_gone() {
        grid.forceActiveFocus();
        grid.currentIndex = 1;
        verify(grid.currentItem.activeFocus);
        menu.open({ ratingKey: "1", type: "movie", title: "M" });
        verify(!grid.activeFocus, "menu has the keys while open");
        grid.model = 0;   // the focused tile is destroyed (deferred delete: let the event loop run)
        wait(50);
        menu.close();
        verify(grid.activeFocus, "focus back on the grid, not the hidden menu");
    }
}
