import QtQuick 2.7
import QtTest 1.0
import "../app/plex"
import "../app/plex/Plex.js" as Plex

// Needs tools/fakeplex.py on port 32400. Test functions run in name order and share Plex.js state.
TestCase {
    id: tc
    name: "Plex"

    readonly property string base: "http://127.0.0.1:32400"
    property var saved: []

    Component { id: timerComponent; Timer {} }
    Store { id: store }

    function setT(fn, ms) {
        var t = timerComponent.createObject(tc, { interval: ms });
        t.triggered.connect(function () { t.destroy(); fn(); });
        t.start();
        return t;
    }
    function clearT(t) {
        if (t && t.running) {
            t.stop();
            t.destroy();
        }
    }

    function initPlex(overrides) {
        var c = { clientId: "", userToken: "", server: null, plexTv: base, setTimeout: setT, clearTimeout: clearT,
                  save: function (s) { saved = saved.concat([JSON.parse(JSON.stringify(s))]); } };
        for (var k in overrides) c[k] = overrides[k];
        Plex.init(c);
    }

    // Runs fn(cb) and waits for the callback.
    function call(fn) {
        var box = { done: false };
        fn(function (err, res) { box.err = err; box.res = res; box.done = true; });
        for (var i = 0; i < 400 && !box.done; ++i) wait(25);
        verify(box.done, "callback never called");
        return box;
    }
    function ok(fn) {
        var r = call(fn);
        compare(r.err, null);
        return r.res;
    }
    function fails(fn) {
        var r = call(fn);
        verify(typeof r.err === "string" && r.err.length > 0, "expected an error string");
        return r.err;
    }

    function http(method, url, headers) {
        var x = new XMLHttpRequest(), box = { done: false };
        x.onreadystatechange = function () { if (x.readyState === XMLHttpRequest.DONE) box.done = true; };
        x.open(method, url);
        for (var k in headers) x.setRequestHeader(k, headers[k]);
        x.send();
        for (var i = 0; i < 400 && !box.done; ++i) wait(25);
        return x;
    }
    function query(url) {
        var q = {};
        url.split("?")[1].split("&").forEach(function (kv) {
            var i = kv.indexOf("=");
            q[decodeURIComponent(kv.slice(0, i))] = decodeURIComponent(kv.slice(i + 1));
        });
        return q;
    }
    // Waits until the fakeplex request log has an entry matching pred.
    function logged(pred) {
        for (var i = 0; i < 40; ++i) {
            var hit = JSON.parse(http("GET", base + "/_log").responseText).filter(pred)[0];
            if (hit) return hit;
            wait(50);
        }
        return null;
    }
    function withServer(patch, fn) {
        var s = Plex.state(), srv = JSON.parse(JSON.stringify(s.server));
        for (var k in patch) srv[k] = patch[k];
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: srv });
        try { fn(); } finally { initPlex({ clientId: s.clientId, userToken: s.userToken, server: s.server }); }
    }
    function meta(rk) { return ok(function (cb) { Plex.metadata(rk, cb); }); }

    function test_01_init() {
        saved = [];
        initPlex({});
        var id = Plex.state().clientId;
        verify(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id), id);
        compare(saved.length, 1);
        compare(saved[0].clientId, id);
        initPlex({ clientId: id });
        compare(saved.length, 1, "nothing changed, nothing saved");
        compare(Plex.state().clientId, id);
        compare(Plex.state().server, null);
    }

    function test_02_pin() {
        var pin = ok(function (cb) { Plex.createPin(cb); });
        verify(pin.id > 0);
        compare(pin.code.length, 4);
        compare(ok(function (cb) { Plex.checkPin(pin.id, cb); }), null);
        wait(3200);
        var n = saved.length;
        compare(ok(function (cb) { Plex.checkPin(pin.id, cb); }), "fake-user-token");
        compare(Plex.state().userToken, "fake-user-token");
        compare(saved.length, n + 1);
        compare(saved[n].userToken, "fake-user-token");
        fails(function (cb) { Plex.checkPin(987654, cb); });
    }

    function test_03_servers_connect() {
        var list = ok(function (cb) { Plex.listServers(cb); });
        compare(list.length, 1, "player resources are filtered out");
        compare(list[0].machineIdentifier, "fakeplex0000machineidentifier");
        verify(list[0].accessToken && list[0].connections.length > 0);

        var bad = JSON.parse(JSON.stringify(list[0]));
        bad.machineIdentifier = bad.clientIdentifier = "un-autre-serveur";
        fails(function (cb) { Plex.connect(bad, cb); });
        compare(Plex.state().server, null, "failed connect keeps the old server");

        var n = saved.length;
        var srv = ok(function (cb) { Plex.connect(list[0], cb); });
        compare(srv.uri, base, "local http twin first");
        compare(srv.token, "fake-server-token");
        compare(srv.name, list[0].name);
        compare(srv.machineIdentifier, list[0].machineIdentifier);
        compare(saved.length, n + 1);
        compare(saved[n].server.uri, base);
        verify(logged(function (e) { return e.path === "/identity"; }));
    }

    function test_04_browse() {
        var secs = ok(function (cb) { Plex.sections(cb); });
        compare(secs.length, 2, "music section filtered out");
        compare(secs[0].type, "movie");
        compare(secs[1].type, "show");

        var first = ok(function (cb) { Plex.sectionItems("1", 0, 50, cb); });
        compare(first.items.length, 50);
        verify(first.totalSize >= 120);
        var second = ok(function (cb) { Plex.sectionItems("1", 50, 50, cb); });
        compare(second.items.length, 50);
        verify(second.items[0].ratingKey !== first.items[0].ratingKey);
        var last = ok(function (cb) { Plex.sectionItems("1", 100, 50, cb); });
        compare(last.items.length, first.totalSize - 100);
        verify(logged(function (e) { return e.query["X-Plex-Container-Start"] === "100"; }));

        compare(ok(function (cb) { Plex.recentlyAdded("1", cb); }).length, 30);
        var cw = ok(function (cb) { Plex.continueWatching(cb); });
        verify(cw.some(function (m) { return m.ratingKey === "1004" && m.viewOffset > 0; }));
    }

    function test_05_metadata_children() {
        var m = meta("1003");
        compare(m.Media[0].Part[0].Stream.length, 5);
        var seasons = ok(function (cb) { Plex.children("2001", cb); });
        compare(seasons.length, 2);
        compare(seasons[0].type, "season");
        var eps = ok(function (cb) { Plex.children(seasons[1].ratingKey, cb); });
        compare(eps.length, 8);
        compare(eps[0].type, "episode");
        compare(eps[0].parentIndex, 2);
        fails(function (cb) { Plex.metadata("999999", cb); });

        compare(Plex.imageUrl("", 200, 300), "");
        compare(meta("1005").thumb, undefined);
        var img = Plex.imageUrl(m.thumb, 200, 300);
        compare(query(img).width, "200");
        compare(query(img).url, m.thumb);
        compare(http("GET", img).status, 200);
    }

    function test_06_canDirectPlay() {
        var expected = { "1001": true, "1002": false, "1003": true, "1004": false, "1005": true, "1006": true, "2201": true };
        for (var rk in expected)
            compare(Plex.canDirectPlay(meta(rk)), expected[rk], "fixture " + rk);

        var m = meta("1003");
        function variant(fn) {
            var c = JSON.parse(JSON.stringify(m));
            fn(c.Media[0], c.Media[0].Part[0].Stream);   // streams: video, aac, dts, srt, pgs
            return Plex.canDirectPlay(c);
        }
        compare(variant(function (md, s) { s[1].selected = false; s[2].selected = true; }), false, "DTS 2nd track");
        compare(variant(function (md, s) { s[3].selected = true; }), false, "SRT selected");
        compare(variant(function (md, s) { s[4].selected = true; }), false, "PGS selected");
        compare(variant(function (md, s) { s[1].codec = "dca"; s[1].profile = "dts"; }), true, "DTS core");
        compare(variant(function (md, s) { s[1].codec = "dca"; s[1].profile = "ma"; }), false, "DTS-HD MA");
        compare(variant(function (md, s) { s[1].codec = "truehd"; }), false, "TrueHD");
        compare(variant(function (md, s) { s[0].profile = "high 10"; }), false, "Hi10P");
        compare(variant(function (md, s) { s[0].bitDepth = 10; }), false, "10-bit");
        compare(variant(function (md, s) { s[0].level = 51; }), false, "level 5.1");
        compare(variant(function (md, s) { s[0].height = 2160; }), false, "4K");
        compare(variant(function (md, s) { s[0].codec = "mpeg2video"; }), true, "MPEG-2");
        compare(variant(function (md, s) { md.container = "wmv"; }), false, "container");
        compare(Plex.canDirectPlay({}), false);
        compare(Plex.canDirectPlay(null), false);
        withServer({ relay: true }, function () { compare(Plex.canDirectPlay(meta("1001")), false, "relay"); });
    }

    function test_07_playback() {
        var movie = meta("1001"), hevc = meta("1002");
        var d = Plex.playback(movie, { offsetMs: 20000 });
        compare(d.protocol, "direct");
        compare(d.offsetMs, 20000);
        verify(d.url.indexOf(base + movie.Media[0].Part[0].key + "?") === 0, d.url);
        var q = query(d.url);
        compare(q["X-Plex-Token"], "fake-server-token");
        compare(q["X-Plex-Client-Identifier"], Plex.state().clientId);
        compare(q["X-Plex-Product"], "Plex2Luxe");
        compare(q["X-Plex-Session-Identifier"], d.session);
        compare(http("GET", d.url, { Range: "bytes=0-99" }).status, 206);
        verify(logged(function (e) { return e.path.indexOf("/decision") > 0 && e.query.directPlay === "1"; }));

        var h = Plex.playback(hevc, { offsetMs: 20000 });
        compare(h.protocol, "hls");
        verify(h.url.indexOf(base + "/video/:/transcode/universal/start.m3u8?") === 0, h.url);
        verify(h.url.indexOf("(") < 0 && h.url.indexOf("%28") > 0, "parentheses encoded");
        q = query(h.url);
        compare(q.path, "/library/metadata/1002");
        compare(q.protocol, "hls");
        compare(q.offset, "20");
        compare(q.directPlay, "0");
        compare(q.directStream, "1");
        compare(q.subtitles, "none");
        compare(q.location, "lan");
        compare(q.maxVideoBitrate, undefined);
        compare(q.session, h.session);
        compare(q["X-Plex-Token"], "fake-server-token");
        compare(q["X-Plex-Platform"], "Generic");
        compare(q["X-Plex-Client-Profile-Name"], "Generic");
        verify(q["X-Plex-Client-Profile-Extra"].indexOf("add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts") === 0);
        verify(Plex.playback(hevc, {}).session !== h.session, "new session each call");
        verify(http("GET", h.url).responseText.indexOf("#EXTM3U") === 0);
        compare(Plex.playback(hevc, { protocol: "direct" }).protocol, "hls", "direct refused when not playable");

        var p = Plex.playback(movie, { protocol: "http" });
        compare(p.protocol, "http");
        verify(p.url.indexOf(base + "/video/:/transcode/universal/start.mkv?") === 0, p.url);
        compare(query(p.url).protocol, "http");
        verify(query(p.url)["X-Plex-Client-Profile-Extra"].indexOf("protocol=http&container=mkv") > 0);
        compare(http("GET", p.url, { Range: "bytes=0-99" }).status, 206);

        withServer({ relay: true }, function () {
            var r = Plex.playback(movie, {});
            compare(r.protocol, "hls", "relay never direct plays");
            compare(query(r.url).maxVideoBitrate, "2000");
            compare(query(r.url).location, "wan");
        });
    }

    function test_08_streams_burn_timeline() {
        http("POST", base + "/_log/clear");
        var m = meta("1003"), part = m.Media[0].Part[0], s = part.Stream;
        compare(ok(function (cb) { Plex.selectStreams(part.id, s[1].id, s[3].id, cb); }), true);
        verify(logged(function (e) {
            return e.method === "PUT" && e.path === "/library/parts/1003" && e.query.audioStreamID === String(s[1].id)
                && e.query.subtitleStreamID === String(s[3].id);
        }));
        compare(Plex.canDirectPlay(m), false, "subtitle selected through selectStreams");
        var b = Plex.playback(m, {});
        compare(b.protocol, "hls");
        compare(query(b.url).subtitles, "burn");
        verify(meta("1003").Media[0].Part[0].Stream[3].selected, "selection stored by the server");

        Plex.timeline(m, "playing", 5000, b.session);
        Plex.timeline(m, "paused", m.duration + 999999, b.session);
        Plex.pingTranscode(b.session);
        Plex.stopTranscode(b.session);
        verify(logged(function (e) {
            return e.path === "/:/timeline" && e.query.state === "playing" && e.query.time === "5000"
                && e.query.ratingKey === "1003" && e.query["X-Plex-Session-Identifier"] === b.session;
        }));
        verify(logged(function (e) { return e.path === "/:/timeline" && e.query.time === String(m.duration); }), "time clamped");
        verify(logged(function (e) { return e.path === "/video/:/transcode/universal/ping" && e.query.session === b.session; }));
        verify(logged(function (e) { return e.path === "/video/:/transcode/universal/stop" && e.query.session === b.session; }));

        ok(function (cb) { Plex.selectStreams(part.id, s[1].id, 0, cb); });
        compare(Plex.canDirectPlay(meta("1003")), true, "subtitle cleared");
    }

    function test_09_hls_broken() {
        var hevc = meta("1002");
        Plex.markHlsBroken();
        var p = Plex.playback(hevc, {});
        compare(p.protocol, "http");
        verify(p.url.indexOf("/start.mkv?") > 0);
        compare(Plex.playback(meta("1001"), {}).protocol, "direct");
    }

    function test_10_errors_abort() {
        var called = false;
        Plex.sections(function () { called = true; });
        Plex.abortAll();
        wait(300);
        verify(!called, "aborted request does not call back");
        withServer({ token: "mauvais" }, function () {
            verify(fails(function (cb) { Plex.sections(cb); }).indexOf("reconnectez") > 0);
        });

        // A timer that fires at once: the request must end with the timeout message, exactly once.
        var s = Plex.state(), calls = [];
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: s.server,
                   setTimeout: function (fn) { fn(); return null; } });
        Plex.sections(function (err) { calls.push(err); });
        wait(300);
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: s.server });
        compare(calls.length, 1);
        verify(calls[0].indexOf("délai") > 0, calls[0]);
    }

    function test_11_logout() {
        var n = saved.length;
        Plex.logout();
        compare(Plex.state().userToken, "");
        compare(Plex.state().server, null);
        compare(saved.length, n + 1);
        compare(saved[n].server, null);
        fails(function (cb) { Plex.sections(cb); });
        compare(Plex.playback(null, {}).url, "");
    }

    function test_12_store() {
        var orig = store.load();
        store.save({ clientId: "abc", userToken: "tok", server: { uri: "http://x", token: "t", name: "Salon é", machineIdentifier: "m" } });
        var s = store.load();
        compare(s.clientId, "abc");
        compare(s.userToken, "tok");
        compare(s.server.name, "Salon é");
        store.save(orig);
        compare(store.load().clientId, orig.clientId);
    }
}
