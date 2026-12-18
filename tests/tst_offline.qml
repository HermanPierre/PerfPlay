import QtQuick 2.7
import QtTest 1.0
import "../app/plex/Plex.js" as Plex
import "../app/plex/DiskRef.js" as DiskRef

// « Voir les fichiers téléchargés sur la Freebox »: offered only when Plex cannot be reached (never on a refusal),
// and DownloadsPage offline plays bare files without asking Plex. "Down" = a timer that fires at once: every request ends
// with the timeout error, synchronously (on the Mac, Qt's XHR never ends on a refused port). The refusal case needs
// tools/fakeplex.py on port 32400.
TestCase {
    id: tc
    name: "Offline"
    when: windowShown
    width: 1227
    height: 685

    readonly property string dead: "http://127.0.0.1:1"
    property var pushed: []
    property var before: null

    QtObject {
        id: fakeDisk
        readonly property bool available: true
        function list(cb) { cb(null, [{ name: "Film (2020)", path: "p1", info: "", bytes: 0, taskId: -1, tag: "abcdef12-5", ratingKey: "5" }]); }
        function space(cb) { cb("x"); }
        function sizeText(b) { return ""; }
        function convInfo(n) { return null; }
        function urls(path, cb) { cb(null, ["http://127.0.0.1:9/a"]); }
    }

    function init() {
        pushed = [];
        before = DiskRef.get();
        DiskRef.set(fakeDisk);
    }
    function cleanup() {
        DiskRef.set(before);
        Plex.init({ clientId: "test", save: function () {} });
    }

    function setup(st, down) {
        st.clientId = "test";
        if (down)
            st.setTimeout = function (fn) { fn(); return null; };
        st.clearTimeout = function () {};
        st.save = function () {};
        Plex.init(st);
    }
    function make(url, props) {
        props.stack = { push: function (u, p) { pushed.push({ url: u, props: p }); }, clear: function () {} };
        var page = createTemporaryObject(Qt.createComponent(url), tc, props);
        verify(page, url);
        return page;
    }

    function test_profiles_down_offers_files() {
        setup({ userToken: "t", profile: "Ado", plexTv: dead }, true);
        var page = make("../app/pages/ProfilePage.qml", {});
        tryVerify(function () { return page.failed; }, 5000);
        verify(page.offline, page.message);
        page.forceActiveFocus();
        keyClick(Qt.Key_Down);
        keyClick(Qt.Key_Return);
        compare(pushed.length, 1);
        compare(pushed[0].url, "pages/DownloadsPage.qml");
        verify(pushed[0].props.offline);
    }

    function test_profiles_refused_no_files() {
        setup({ userToken: "not-a-token", profile: "Ado", plexTv: "http://127.0.0.1:32400" });   // fakeplex: 401
        var page = make("../app/pages/ProfilePage.qml", {});
        tryVerify(function () { return page.failed; }, 5000);
        verify(!page.offline, page.message);
    }

    function test_login_server_down_offers_files() {
        setup({ userToken: "t", plexTv: dead }, true);
        var page = make("../app/pages/LoginPage.qml", {});
        tryVerify(function () { return page.phase === "error"; }, 5000);
        verify(page.offline, page.message);
        page.servers = [{ name: "S", machineIdentifier: "m", connections: [{ uri: dead, local: true }] }];
        page.connectTo(0);   // plex.tv fine but the server does not answer
        tryVerify(function () { return page.phase === "error"; }, 5000);
        verify(page.offline, page.message);
        page.fail("Aucun serveur Plex n'est associé à ce compte.", function () {});
        verify(!page.offline);
    }

    function test_home_server_down_tiles() {
        setup({ userToken: "t", plexTv: dead, server: { uri: dead, token: "x", name: "S", machineIdentifier: "m" } }, true);
        var page = make("../app/pages/HomePage.qml", {});
        tryVerify(function () { return page.ready; }, 5000);
        var lib = page.lists["lib"] || [];
        compare(lib.length, 2);
        compare(lib[1].type, "offline");
        page.open(lib[1]);
        compare(pushed[0].url, "pages/DownloadsPage.qml");
        verify(pushed[0].props.offline);
    }

    function test_downloads_offline_plays_bare() {
        setup({ userToken: "t", profile: "Enfants", server: { uri: dead, token: "x", name: "S", machineIdentifier: "m" } }, true);
        var page = make("../app/pages/DownloadsPage.qml", { offline: true });
        var got = null;
        page.resolve({ name: "Film (2020)", ratingKey: "5" }, function (it) { got = it; });
        compare(got.type, "local", "at once, no Plex request, even under a profile");
        compare(got.title, "Film (2020)");
        page.play({ name: "Film (2020)", ratingKey: "5", path: "p1" });
        compare(pushed.length, 1);
        compare(pushed[0].url, "pages/PlayerPage.qml");
        compare(pushed[0].props.item.type, "local");

        var online = make("../app/pages/DownloadsPage.qml", {});
        got = undefined;
        online.resolve({ name: "Film (2020)", ratingKey: "5" }, function (it) { got = it; });
        tryVerify(function () { return got !== undefined; }, 5000);
        compare(got, null, "online, a profile still needs the server");
    }
}
