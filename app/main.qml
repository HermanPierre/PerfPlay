import QtQuick 2.4
import fbx.application 1.0
import "plex"
import "plex/Plex.js" as Plex
import "plex/DiskRef.js" as DiskRef

Application {
    id: app

    // "--name=value" after "--" on the qmlscene command line (tests: --plex-tv=http://127.0.0.1:32400).
    function arg(name) {
        var a = Qt.application.arguments, prefix = "--" + name + "=";
        for (var i = 0; i < a.length; ++i)
            if (a[i].indexOf(prefix) === 0)
                return a[i].slice(prefix.length);
        return "";
    }

    // XMLHttpRequest has no timeout on Qt 5: Plex.js gets timers from here.
    Component { id: timerComponent; Timer {} }
    function setTimeout(fn, ms) {
        var t = timerComponent.createObject(app, { interval: ms });
        t.triggered.connect(function () { t.destroy(); fn(); });
        t.start();
        return t;
    }
    function clearTimeout(t) {
        if (t && t.running) {
            t.stop();
            t.destroy();
        }
    }

    Store { id: store }

    // Freebox Server disk (offline copies). A Loader: a missing fbx.web/Shell (desktop) must not break the app.
    Loader {
        source: "plex/Disk.qml"
        onLoaded: DiskRef.set(item)
    }

    // The window is transparent on the box; hide the backdrop while video plays behind it.
    Rectangle {
        anchors.fill: parent
        color: "#101014"
        visible: !(stack.current && stack.current.videoPage === true)
    }

    PageStack {
        id: stack
        anchors.fill: parent
        focus: true
    }

    Component.onCompleted: {
        var s = store.load();
        Plex.init({
            clientId: s.clientId,
            userToken: s.userToken,
            server: s.server,
            profile: s.profile,
            trackPrefs: s.trackPrefs,
            downloads: s.downloads,
            plexTv: arg("plex-tv") || "https://plex.tv",
            setTimeout: setTimeout,
            clearTimeout: clearTimeout,
            save: store.save
        });
        // Every start with a token asks "Qui regarde ?" on a Plex Home account, even with no server saved yet (a switch
        // saves the profile's token before connecting): never reopen a profile on its own, it may be PIN-protected.
        // ProfilePage goes on to Home (or LoginPage without a server) when there is no Plex Home.
        stack.push(s.userToken ? "pages/ProfilePage.qml" : "pages/LoginPage.qml");
    }
}
