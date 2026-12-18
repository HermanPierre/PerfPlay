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

        // Shows filter on their episodes: plain "unwatched" would keep every show (shows have no viewCount).
        var shows = ok(function (cb) { Plex.sectionItems("2", 0, 50, cb, { type: "show" }); });
        verify(ok(function (cb) { Plex.sectionItems("2", 0, 50, cb, { type: "show", filters: { unwatched: true } }); }).totalSize
               < shows.totalSize, "Non vus on shows");
        verify(logged(function (e) { return e.query.unwatchedLeaves === "1" && e.query.type === "2"; }));
        var byYear = ok(function (cb) { Plex.sectionItems("1", 0, 50, cb, { type: "movie", sort: "year:desc" }); }).items;
        verify(byYear.every(function (m, i) { return !i || byYear[i - 1].year >= m.year; }), "year:desc");
        verify(ok(function (cb) { Plex.filterValues("1", "genre", "movie", cb); }).length > 0);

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

        // A copy Plex converted for the box plays as is; only the subtitle rule is left.
        var hi10 = JSON.parse(JSON.stringify(m));
        hi10.Media[0].Part[0].Stream[0].profile = "high 10";
        compare(Plex.boxCanPlay(hi10, true), false, "Hi10P: converted before download");
        compare(Plex.canDirectPlay(hi10, true, false, true), true, "converted copy");
        hi10.Media[0].Part[0].Stream[3].selected = true;
        compare(Plex.canDirectPlay(hi10, true, true, true), true, "converted copy, SRT drawn by the app");
        hi10.Media[0].Part[0].Stream[3].selected = false;
        hi10.Media[0].Part[0].Stream[4].selected = true;
        compare(Plex.canDirectPlay(hi10, true, true, true), false, "converted copy, PGS needs a burn");
        compare(Plex.boxCanPlay(meta("1003"), true), true, "subtitles do not count");
        compare(Plex.streamsText(meta("1003")), "Vidéo H.264 720p · Audio AAC Français", "Fichier local OSD line");

        // The same rules, as the reasons the Téléchargements info box shows.
        compare(Plex.boxIssues(meta("1001"), true).length, 0);
        function issues(fn) {
            var c = JSON.parse(JSON.stringify(m));
            fn(c.Media[0], c.Media[0].Part[0].Stream);
            return Plex.boxIssues(c, true).join(" | ");
        }
        compare(issues(function (md, s) { s[0].codec = "hevc"; s[0].bitDepth = 10; }), "La Freebox ne lit pas la vidéo HEVC.");
        compare(issues(function (md, s) { s[0].profile = "high 10"; s[0].level = 51; }), "La Freebox ne lit pas la vidéo en 10 bits. | La Freebox ne lit pas la vidéo H.264 niveau 5.1.");
        compare(issues(function (md, s) { s[1].selected = false; s[2].selected = true; s[2].profile = "ma"; }),
                "La Freebox ne lit pas le son DTS-HD.")
        compare(issues(function (md, s) { s[1].selected = false; s[2].selected = true; }), "", "the language is not listed");
        compare(issues(function (md, s) { s[1].codec = "truehd"; s[0].height = 2160; }), "La Freebox ne lit pas l'image en 4K. | La Freebox ne lit pas le son TrueHD.");
    }

    function test_06b_quality_memory() {
        var keep = Plex.state();   // later tests use the server connected in test_03
        initPlex({ profile: "Moi" });
        var ep1 = { ratingKey: "11", grandparentRatingKey: "10" }, ep2 = { ratingKey: "12", grandparentRatingKey: "10" };
        Plex.rememberQuality(ep1, 8000);
        compare(Plex.savedQuality(ep2), 8000, "next episode of the show keeps it");
        compare(Plex.savedQuality({ ratingKey: "20" }), 0, "another title starts in original");
        compare(Plex.savedQuality({ type: "local" }), 0, "bare file");
        Plex.rememberQuality(ep2, 0);
        compare(Plex.savedQuality(ep1), 0, "back to original");
        initPlex({ profile: "Enfants", qualityPrefs: { "Moi|10": 4000 } });
        compare(Plex.savedQuality(ep1), 0, "per profile");
        initPlex({ profile: "Moi", qualityPrefs: { "Moi|10": 4000 } });
        compare(Plex.savedQuality(ep1), 4000, "kept across restarts");
        initPlex(keep);
    }

    function test_06e_player_models() {
        function file(v) {
            return { ratingKey: "1", Media: [{ container: "mkv", Part: [{ key: "/f", Stream: [v, { streamType: 2, codec: "eac3" }] }] }] };
        }
        var hevc4k = file({ streamType: 1, codec: "hevc", height: 2160, bitDepth: 10 });
        var mpeg2 = file({ streamType: 1, codec: "mpeg2video", height: 576 });
        var dv5 = file({ streamType: 1, codec: "hevc", height: 2160, DOVIPresent: true, DOVIBLCompatID: 0 });
        var dv8 = file({ streamType: 1, codec: "hevc", height: 2160, DOVIPresent: true, DOVIBLCompatID: 1 });
        Plex.setPlayer("fbx6hd");
        compare(Plex.boxIssues(hevc4k, true).length, 2, "Révolution: no 4K, no HEVC");
        verify(Plex.boxCanPlay(mpeg2, true));
        Plex.setPlayer("fbx7hd-delta");
        compare(Plex.boxIssues(hevc4k, true), [], "Devialet plays HEVC 4K 10-bit");
        verify(!Plex.boxCanPlay(mpeg2, true), "old codecs left to Plex there");
        verify(!Plex.boxCanPlay(dv5, true), "Dolby Vision 5 has no HDR10 layer");
        verify(Plex.boxCanPlay(dv8, true));
        verify(Plex.profileExtra("http").indexOf("videoCodec=h264,hevc,vp9") > 0);
        Plex.markDirectBroken();
        compare(Plex.boxIssues(hevc4k, true).length, 3, "after a refused direct play: no 4K, no HEVC, no E-AC3");
        verify(!Plex.boxCanPlay(mpeg2, true), "safe rules: H.264 only");
        verify(Plex.profileExtra("http").indexOf("videoCodec=h264&audioCodec=aac,ac3&") > 0);
        Plex.setPlayer("");
        verify(Plex.boxCanPlay(mpeg2, true), "a new start: the model's rules again");
    }

    function test_06f_audit_fixes() {
        var keep = Plex.state();
        var silent = { ratingKey: "1", Media: [{ container: "mkv", Part: [{ key: "/f", Stream: [{ streamType: 1, codec: "h264", height: 720 }] }] }] };
        compare(Plex.boxIssues(silent, true), [], "no audio track is not an audio problem");

        function ep(subs) {
            return { type: "episode", grandparentRatingKey: "77", Media: [{ Part: [{ id: 5, key: "/e", Stream: [
                { streamType: 2, id: 1, languageCode: "fra", selected: true }].concat(subs) }] }] };
        }
        Plex.rememberTracks(ep([{ streamType: 3, id: 2, languageCode: "fra", forced: true, selected: true }]));
        var changed = "not called";
        Plex.applyShowTracks(ep([{ streamType: 3, id: 3, languageCode: "fra" }]), function (e, c) { changed = c; });
        compare(changed, false, "forced only: the full French subtitles stay off");

        var err = "";
        Plex.conversion({ q: 1, i: 1, u: "http://another-server:32400", p: "" }, function (e) { err = e; });
        verify(/autre serveur/.test(err), "another server's queue item is not polled");
        verify(Plex.unreachable("Serveur Plex injoignable") && !Plex.unreachable("Élément introuvable"));
        initPlex(keep);
    }

    function test_06d_downloading_badge() {
        var keep = Plex.state(), tag = Plex.downloadTag("1004");
        Plex.setDownloading(tag, true);
        verify(Plex.downloadBusy("1004"), "yellow while the copy comes");
        verify(!Plex.downloadBusy("1005"));
        initPlex(Plex.state());
        verify(Plex.downloadBusy("1004"), "kept across restarts");
        Plex.setDownloading(tag, false);
        verify(!Plex.downloadBusy("1004"), "blue once done");
        initPlex(keep);
    }

    function test_06c_conversion() {
        var c = ok(function (cb) { Plex.convert(meta("1004"), cb); });
        compare(c.q, 1);
        verify(c.i > 0);
        var add = logged(function (e) { return e.path === "/downloadQueue/1/add"; });
        compare(add.query.keys, "/library/metadata/1004");
        compare(add.query.subtitles, "none");
        verify(add.query["X-Plex-Client-Profile-Extra"].indexOf("context=static") > 0, "static transcode target");
        function poll() {
            var box = { done: false };
            Plex.conversion(c, function (err, st, pct) { box = { done: true, err: err, st: st, pct: pct }; });
            for (var i = 0; i < 400 && !box.done; ++i) wait(25);
            compare(box.err, null);
            return box;
        }
        var first = poll();
        compare(first.st, "processing");
        compare(first.pct, 40);
        compare(poll().st, "available");
        compare(http("GET", Plex.conversionUrl(c)).status, 200);
        Plex.endConversion(c);
        verify(logged(function (e) { return e.method === "DELETE" && e.path === "/downloadQueue/1/items/" + c.i; }), "freed on Plex");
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
        compare(q["X-Plex-Product"], "PerfPlay");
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
        var again = Plex.playback(hevc, { id: h.id, maxVideoBitrate: 2000 });   // quality change: one stream on the server
        compare(query(again.url)["X-Plex-Session-Identifier"], h.id);
        verify(again.session !== h.session, "new transcode under the same playback session");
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

    function test_07b_converted_details() {
        // maxOffsetAvailable (absolute s) first, else progress (% of the duration from the start offset); complete = the end.
        compare(Plex.convertedMs({ maxOffsetAvailable: 39.5, progress: 5 }, 0, 734000), 39500);
        compare(Plex.convertedMs({ maxOffsetAvailable: 0, progress: 5 }, 367000, 734000), 403700);
        compare(Plex.convertedMs({ progress: 99 }, 367000, 734000), 734000, "never past the end");
        compare(Plex.convertedMs({ complete: true, progress: 1 }, 0, 734000), 734000);

        // Decision streams carry the output codec and the id of the source stream.
        var src = { Media: [{ Part: [{ Stream: [{ id: 1, streamType: 1, codec: "hevc" }, { id: 2, streamType: 2, codec: "truehd" }] }] }] };
        var st = [{ id: "1", streamType: 1, codec: "h264", height: 1080, decision: "transcode" },
                  { id: "2", streamType: 2, codec: "aac", decision: "transcode" }];
        var c = { Metadata: [{ Media: [{ Part: [{ Stream: st }] }] }] };
        compare(Plex.decisionText(src, c), "Vidéo HEVC → H.264 1080p · Audio TrueHD → AAC");
        st[0] = { id: "1", streamType: 1, codec: "h264", decision: "copy" };
        st[1] = { id: "2", streamType: 2, codec: "ac3", decision: "copy" };
        compare(Plex.decisionText(src, c), "Vidéo H.264 copiée · Audio AC3 copié");
        compare(Plex.decisionText(src, {}), "");

        // Through the server: the player gets the decision text, then reads how far the session is converted.
        var hevc = meta("1002"), h = Plex.playback(hevc, { offsetMs: 60000 }), box = { n: 0 };
        h.decided = function () { box.n++; };
        tryVerify(function () { return box.n === 1; }, 5000, "decided() once the decision answers");
        compare(h.details, "", "the fake decision has no Metadata");
        var dur = +hevc.duration;
        compare(ok(function (cb) { Plex.transcodeConverted(h.session, 60000, dur, cb); }), 60000 + dur / 4);
        fails(function (cb) { Plex.transcodeConverted("no-such-session", 0, dur, cb); });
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

    function test_08b_text_subtitles() {
        var ep = meta("2201"), part = ep.Media[0].Part[0], s = part.Stream;   // video, aac, embedded srt fre, sidecar srt eng
        compare(Plex.textSubtitle(ep), null, "nothing selected");
        fails(function (cb) { Plex.subtitleCues(ep, cb); });

        http("POST", base + "/_log/clear");
        ok(function (cb) { Plex.selectStreams(part.id, undefined, s[3].id, cb); });
        compare(Plex.textSubtitle(ep).id, s[3].id);
        compare(Plex.canDirectPlay(ep), false, "a subtitle still forces a burn by default");
        compare(Plex.canDirectPlay(ep, false, true), true, "drawn by the app");
        compare(Plex.playback(ep, {}).protocol, "hls");
        var d = Plex.playback(ep, { clientSubs: true });
        compare(d.protocol, "direct");
        verify(logged(function (e) {
            return e.path.indexOf("/decision") > 0 && e.query.session === d.session && e.query.subtitles === "none";
        }), "no burn asked in the decision");
        var cues = ok(function (cb) { Plex.subtitleCues(ep, cb); });
        compare(cues.length, 2);
        compare(cues[0].t, "Bonjour & bienvenue à l'écluse (eng)", "sidecar asked in UTF-8, parsed");
        compare(cues[1].top, true);
        verify(logged(function (e) { return e.path === "/library/streams/" + s[3].id && e.query.encoding === "utf-8"; }));
        var gone = JSON.parse(JSON.stringify(ep));
        gone.Media[0].Part[0].Stream[3].key = "/library/streams/1";
        fails(function (cb) { Plex.subtitleCues(gone, cb); });
        verify(logged(function (e) { return e.path === "/library/streams/1" && e.query.encoding === undefined; }), "bare key tried last");

        ok(function (cb) { Plex.selectStreams(part.id, undefined, s[2].id, cb); });
        cues = ok(function (cb) { Plex.subtitleCues(ep, cb); });
        compare(cues[0].s, 1000);
        compare(cues[1].t, "Deuxième réplique (fre)", "embedded track extracted by the server");
        var x = logged(function (e) { return e.path === "/subtitles/:/transcode/universal/start"; });
        verify(x && x.query.subtitles === "sidecar" && x.query.path === "/library/metadata/2201" && x.query.session);
        verify(x.query["X-Plex-Client-Profile-Extra"].indexOf("type=subtitleProfile&context=all&protocol=http&container=srt") > 0);
        verify(logged(function (e) { return e.path === "/video/:/transcode/universal/stop" && e.query.session === x.query.session; }));

        // Kept with an offline copy: the selected embedded track (extraction URL, session opened) and the sidecar file.
        var box = { done: false };
        Plex.subtitleFiles(ep, function (list) { box = { done: true, list: list }; });
        for (var i = 0; i < 400 && !box.done; ++i) wait(25);
        compare(box.list.length, 2);
        compare(box.list[0].id, s[2].id);
        compare(box.list[0].chosen, true);
        verify(box.list[0].url.indexOf("/subtitles/:/transcode/universal/start?") > 0);
        compare(http("GET", box.list[0].url).status, 200, "the Freebox can fetch it: the decision opened the session");
        compare(box.list[1].id, s[3].id);
        compare(box.list[1].chosen, false);
        compare(query(box.list[1].url).encoding, "utf-8");
        compare(http("GET", box.list[1].url).status, 200);
        ok(function (cb) { Plex.selectStreams(part.id, undefined, 0, cb); });

        var m = meta("1003"), ms = m.Media[0].Part[0].Stream;   // video, aac, dts, srt, pgs
        ok(function (cb) { Plex.selectStreams(m.Media[0].Part[0].id, ms[1].id, ms[4].id, cb); });
        compare(Plex.textSubtitle(m), null, "PGS is an image");
        compare(Plex.canDirectPlay(m, false, true), false, "PGS is still burned");
        compare(query(Plex.playback(m, { clientSubs: true }).url).subtitles, "burn");
        ok(function (cb) { Plex.selectStreams(m.Media[0].Part[0].id, ms[1].id, 0, cb); });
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

    function test_11_actions() {
        http("POST", base + "/_log/clear");
        compare(ok(function (cb) { Plex.removeFromContinue("2203", cb); }), true);
        verify(logged(function (e) {
            return e.method === "PUT" && e.path === "/actions/removeFromContinueWatching" && e.query.ratingKey === "2203";
        }));
        var cw = ok(function (cb) { Plex.continueWatching(cb); });
        verify(!cw.some(function (m) { return m.ratingKey === "2203"; }), "removed from continue");
        verify(cw.some(function (m) { return m.ratingKey === "1004"; }), "others kept");

        compare(ok(function (cb) { Plex.markWatched("1001", cb); }), true);
        verify(logged(function (e) {
            return e.method === "GET" && e.path === "/:/scrobble" && e.query.key === "1001"
                && e.query.identifier === "com.plexapp.plugins.library";
        }));
        compare(meta("1001").viewCount, 1);
        verify(!meta("1001").viewOffset);
        compare(ok(function (cb) { Plex.markUnwatched("1001", cb); }), true);
        verify(logged(function (e) { return e.path === "/:/unscrobble" && e.query.key === "1001"; }));
        verify(!meta("1001").viewCount);

        function eps() { return ok(function (cb) { Plex.children("2101", cb); }); }
        ok(function (cb) { Plex.markWatched("2001", cb); });
        verify(eps().every(function (e) { return e.viewCount === 1 && !e.viewOffset; }), "show: every episode watched");
        ok(function (cb) { Plex.markUnwatched("2101", cb); });
        verify(eps().every(function (e) { return !e.viewCount && !e.viewOffset; }), "season: every episode unwatched");

        compare(ok(function (cb) { Plex.refreshMetadata("1001", cb); }), true);
        verify(logged(function (e) { return e.method === "PUT" && e.path === "/library/metadata/1001/refresh"; }));
        fails(function (cb) { Plex.markWatched("999999", cb); });
    }

    function test_12_search() {
        compare(ok(function (cb) { Plex.search("  ", cb); }).length, 0);
        var r = ok(function (cb) { Plex.search("ete", cb); });
        var rank = { movie: 0, show: 1, season: 1, episode: 2 }, last = 0;
        r.forEach(function (m) {
            verify(rank[m.type] !== undefined, m.type);
            verify(rank[m.type] >= last, "movies, then shows, then episodes");
            last = rank[m.type];
        });
        verify(r.some(function (m) { return m.type === "movie"; }));
        verify(r.some(function (m) { return m.ratingKey === "2001"; }), "accent insensitive");
        var e = logged(function (e) { return e.path === "/hubs/search" && e.query.query === "ete"; });
        verify(e);
        compare(e.query.limit, "30");
        compare(e.query.includeCollections, "0");
        var eps = ok(function (cb) { Plex.search("ÉCLUSE", cb); });
        verify(eps.length > 0);
        verify(eps.every(function (m) {
            return m.type === "episode" && m.grandparentTitle === "Les Chroniques de l'Été" && m.parentIndex > 0 && m.index > 0;
        }));
    }

    // Switching sets server = null: runs after every test that needs the server.
    function test_13_profiles() {
        var users = ok(function (cb) { Plex.homeUsers(cb); });
        compare(users.length, 3);
        function named(t) { return users.filter(function (u) { return u.title === t; })[0]; }
        var main = named("Principal"), ado = named("Ado"), kids = named("Enfants");
        verify(main && main.admin && !main.protected);
        verify(ado && ado.uuid && ado.protected && !ado.admin);
        verify(kids && kids.uuid);

        compare(fails(function (cb) { Plex.switchUser(ado.uuid, "0000", cb); }), "PIN");
        compare(fails(function (cb) { Plex.switchUser(ado.uuid, "", cb); }), "PIN");
        compare(Plex.state().profile, "");
        var before = Plex.state().userToken, n = saved.length;
        ok(function (cb) { Plex.switchUser(ado.uuid, "1234", cb); });
        var s = Plex.state();
        verify(s.userToken && s.userToken !== before, "new token");
        compare(s.server, null);
        compare(s.profile, "Ado");
        compare(saved.length, n + 1);
        compare(saved[n].profile, "Ado");
        verify(logged(function (e) {
            return e.method === "POST" && e.path === "/api/v2/home/users/" + ado.uuid + "/switch" && e.query.pin === "1234";
        }));
        compare(ok(function (cb) { Plex.listServers(cb); }).length, 1, "profile token accepted");

        ok(function (cb) { Plex.switchUser(kids.uuid, "", cb); });
        compare(Plex.state().profile, "Enfants");
        verify(Plex.state().userToken !== s.userToken, "one token per profile");
        var es = ok(function (cb) { Plex.listServers(cb); })[0];
        compare(ok(function (cb) { Plex.connect(es, cb); }).token, "fake-server-token-fakeenfants", "the profile's own server token");
        compare(ok(function (cb) { Plex.sections(cb); }).map(function (x) { return String(x.key); }).join(), "1", "its library only");
        fails(function (cb) { Plex.metadata("2001", cb); });

        s = Plex.state();
        var down = base + "/down";   // plex.tv failing (404); a closed port hangs Qt's XHR until the 10 s timeout
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: null, profile: s.profile, plexTv: down });
        compare(Plex.state().profile, "Enfants", "profile restored by init");
        fails(function (cb) { Plex.homeUsers(cb); });   // plex.tv down is an error, not "no Plex Home"
        // ...so the start gate never reopens a profile on its own: neither a token without server, nor the last profile.
        compare(gate(), "", "token without server");
        var srv = { uri: base, token: "fake-server-token", name: "S", machineIdentifier: "m" };
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: srv, profile: s.profile, plexTv: down });
        compare(gate(), "", "last profile");
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: srv, profile: "", plexTv: down });
        compare(gate(), "pages/HomePage.qml", "plex.tv says 404 (no Plex Home): the account starts");
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: srv, profile: "", plexTv: base,
                   setTimeout: function (fn) { fn(); return null; } });   // every request times out at once
        compare(gate(), "", "plex.tv not answering: the saved account token does not open Home");
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: srv, profile: "Ado", plexTv: base });
        compare(gate(), "", "plex.tv up: the saved PIN profile asks again");
        initPlex({ clientId: s.clientId, userToken: s.userToken, server: null, profile: s.profile });
    }

    // Opens ProfilePage on the current Plex state: the page it clears the stack to, or "" if it stays on its error or chooser.
    function gate() {
        var to = { url: "" };
        var page = createTemporaryObject(Qt.createComponent("../app/pages/ProfilePage.qml"), tc,
                                         { stack: { clear: function (u) { to.url = u; } } });
        tryVerify(function () { return to.url || page.failed || page.users.length > 1; }, 5000);
        return to.url;
    }

    function test_14_logout() {
        var n = saved.length;
        Plex.logout();
        compare(Plex.state().userToken, "");
        compare(Plex.state().server, null);
        compare(Plex.state().profile, "");
        compare(saved.length, n + 1);
        compare(saved[n].server, null);
        fails(function (cb) { Plex.sections(cb); });
        fails(function (cb) { Plex.markWatched("1001", cb); });
        compare(Plex.playback(null, {}).url, "");
    }

    function test_15_store() {
        var orig = store.load();
        store.save({ clientId: "abc", userToken: "tok", server: { uri: "http://x", token: "t", name: "Salon é", machineIdentifier: "m" },
                     profile: "Ado" });
        var s = store.load();
        compare(s.clientId, "abc");
        compare(s.userToken, "tok");
        compare(s.server.name, "Salon é");
        compare(s.profile, "Ado");
        store.save(orig);
        compare(store.load().clientId, orig.clientId);
    }
}
