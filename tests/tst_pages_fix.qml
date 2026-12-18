import QtQuick 2.7
import QtTest 1.0
import "../app/plex/Plex.js" as Plex

// LoginPage right after linking: a plex.tv error on the profile check must stop on an error (never go on as the
// owner, past its PIN); a 404 still means "no Plex Home". Needs tools/fakeplex.py on port 32400 for the 404 case.
TestCase {
    id: tc
    name: "PagesFix"

    readonly property string base: "http://127.0.0.1:32400"

    function login(plexTv, setTimeoutFn, cleared) {
        Plex.init({ clientId: "test", userToken: "fake-server-token", server: null,   // accepted by fakeplex: /down answers 404, not 401
                    plexTv: plexTv, setTimeout: setTimeoutFn,
                    clearTimeout: function () {}, save: function () {} });
        var page = createTemporaryObject(Qt.createComponent("../app/pages/LoginPage.qml"), tc,
                                         { stack: { clear: function (u) { cleared.push(u); } } });
        verify(page);
        page.checkProfiles();
        return page;
    }

    function test_profiles_error_stops() {
        var cleared = [];
        // A timer that fires at once: the request ends with the timeout error, synchronously.
        var page = login(base, function (fn) { fn(); return null; }, cleared);
        compare(page.phase, "error");
        verify(page.message.indexOf("profils") >= 0, page.message);
        compare(cleared.length, 0, "neither Home nor ProfilePage");
    }

    function test_profiles_404_goes_on() {
        var cleared = [];
        var page = login(base + "/down", undefined, cleared);   // fakeplex answers 404 there
        tryVerify(function () { return page.phase === "error"; }, 5000);
        verify(page.message.indexOf("serveurs") >= 0, page.message);   // went on to the server list
        compare(cleared.length, 0);
    }

    function cleanup() {
        Plex.init({ clientId: "test", save: function () {} });   // Plex.js state may be shared with the other test files
    }
}
