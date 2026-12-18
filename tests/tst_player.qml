import QtQuick 2.7
import QtTest 1.0

// PlayerPage with no Plex server: a bare offline copy (Téléchargements) whose addresses all fail.
TestCase {
    id: tc
    name: "Player"
    width: 1227
    height: 685

    function test_01_local_copy_fails_to_error_screen() {
        var page = createTemporaryObject(Qt.createComponent("../app/pages/PlayerPage.qml"), tc, {
            stack: { pop: function () {} }, item: { title: "x", type: "local" },
            localUrls: ["http://127.0.0.1:9/a", "http://127.0.0.1:9/b"] });   // port 9: refused at once
        verify(page, "PlayerPage loads");
        tryVerify(function () { return page.failed; }, 5000, "each address tried once, then the error screen");
        compare(page.p, null);
        page.seekTarget = 5000;   // a debounced seek firing after the session died must not freeze the OSD time
        page.commitSeek();
        compare(page.seekTarget, -1);
    }
}
