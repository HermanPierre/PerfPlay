import QtQuick 2.4
import fbx.application 1.0
import "plex"
import "plex/Plex.js" as Plex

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

    // shortcut: temporary on-box display diagnostic, remove once the TV shows the app
    Timer {
        interval: 5000; repeat: true; running: true
        onTriggered: {
            var p = stack.current;
            console.log("DIAG win", app.width, app.height, app.visible, app.visibility, "active", app.active,
                "| page", p ? p.width + "x" + p.height : "none", p ? p.visible : "", p ? p.phase : "", "code", p ? p.code : "");
        }
    }

    Component.onCompleted: {
        var s = store.load();
        Plex.init({
            clientId: s.clientId,
            userToken: s.userToken,
            server: s.server,
            plexTv: arg("plex-tv") || "https://plex.tv",
            setTimeout: setTimeout,
            clearTimeout: clearTimeout,
            save: store.save
        });
        stack.push(s.userToken && s.server ? "pages/HomePage.qml" : "pages/LoginPage.qml");
    }
}
