import QtQuick 2.7
import QtTest 1.0
import "../app/plex/Plex.js" as Plex

// Player episode strip (fakeplex on 127.0.0.1:32400): the season row shows another season's episodes in the tiles.
TestCase {
    id: tc
    name: "Strip"
    width: 1227
    height: 685

    Component { id: tcomp; Timer {} }
    function setT(fn, ms) { var t = tcomp.createObject(tc, { interval: ms }); t.triggered.connect(function () { t.destroy(); fn(); }); t.start(); return t; }
    function clearT(t) { if (t && t.running) { t.stop(); t.destroy(); } }

    function test_seasons() {
        Plex.init({ clientId: "strip", userToken: "fake-user-token", plexTv: "http://127.0.0.1:32400",
                    server: { uri: "http://127.0.0.1:32400", token: "fake-server-token", machineIdentifier: "fakeplex0000machineidentifier" },
                    setTimeout: setT, clearTimeout: clearT, save: function () {} });
        var box = { m: null };
        Plex.metadata("2201", function (e, m) { box.m = m; });   // S1E1
        tryVerify(function () { return box.m !== null; }, 5000, "episode metadata");
        var page = createTemporaryObject(Qt.createComponent("../app/pages/PlayerPage.qml"), tc,
                                         { stack: { pop: function () {} }, item: box.m });
        verify(page, "PlayerPage loads");
        page.openEpisodes();
        tryVerify(function () { return page.episodes.length === 8 && page.seasons.length === 2; }, 5000, "season 1 and the season row");
        compare(page.seasonIdx, 0);
        compare(page.epRow, 1, "tiles first");
        page.epKey(Qt.Key_Up);
        compare(page.epRow, 2, "Up: the season row");
        page.epKey(Qt.Key_Right);
        tryVerify(function () { return page.episodes.length === 8 && String(page.episodes[0].ratingKey) === "2209"; }, 5000, "season 2 in the tiles");
        compare(page.seasonIdx, 1);
        compare(page.epButtons.length, 0, "no previous/next buttons on another season");
        page.epKey(Qt.Key_Return);
        compare(page.epRow, 1, "OK on the season row: its episodes");
        page.epKey(Qt.Key_Up);
        page.epKey(Qt.Key_Up);
        compare(page.epOpen, false, "Up past the top row closes the strip");
        page.openEpisodes();
        tryVerify(function () { return String(page.epSeason) === "2101" && page.episodes.length === 8; }, 5000, "reopens on the playing season");
        compare(page.seasonIdx, 0);
    }
}
