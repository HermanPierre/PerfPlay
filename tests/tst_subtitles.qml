import QtQuick 2.7
import QtTest 1.0
import "../app/plex/Plex.js" as Plex
import "../app/plex/SubtitleSearch.js" as Subs

// Online subtitle search against tools/fakeplex.py on port 32400 (movie 1010: no other test reads its streams).
TestCase {
    id: tc
    name: "SubtitleSearch"

    Component { id: timerComponent; Timer {} }
    function setT(fn, ms) {
        var t = timerComponent.createObject(tc, { interval: ms });
        t.triggered.connect(function () { t.destroy(); fn(); });
        t.start();
        return t;
    }
    function clearT(t) { if (t && t.running) { t.stop(); t.destroy(); } }

    function call(fn) {
        var box = { done: false };
        fn(function (err, res) { box.err = err; box.res = res; box.done = true; });
        tryVerify(function () { return box.done; }, 10000, "callback never called");
        return box;
    }

    function test_search_download() {
        var base = "http://127.0.0.1:32400";
        Plex.init({ clientId: "t", userToken: "fake-user-token", plexTv: base, setTimeout: setT, clearTimeout: clearT,
                    server: { uri: base, token: "fake-server-token", machineIdentifier: "fakeplex0000machineidentifier" },
                    save: function () {} });
        var r = call(function (cb) { Subs.search("1010", "fr", cb); });
        compare(r.err, null);
        compare(r.res.map(function (s) { return Number(s.score); }).join(","), "978,812,455,37", "best score first");
        verify(r.res.some(function (s) { return s.hearingImpaired; }));
        compare(call(function (cb) { Subs.search("1010", "de", cb); }).res.length, 0);
        verify(call(function (cb) { Subs.search("1010", "fre", cb); }).err, "3-letter code: the server answers 500");

        var before = Subs.subtitleIds(call(function (cb) { Plex.metadata("1010", cb); }).res);
        compare(call(function (cb) { Subs.download("1010", r.res[0], cb); }).err, null);
        var s = null;
        for (var i = 0; i < 20 && !s; ++i) {   // the server installs it a moment after the PUT
            wait(200);
            s = Subs.added(call(function (cb) { Plex.metadata("1010", cb); }).res, before);
        }
        verify(s, "new subtitle stream");
        compare(s.languageCode, "fre");
        verify(s.key);
    }
}
