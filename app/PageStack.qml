import QtQuick 2.4

// Keeps every pushed page alive (hidden) so Back is instant and keeps scroll/state.
// The SDK's fbx.ui.page Stack recreates pages on pop, which would refetch everything.
// shortcut: no depth limit, fine for the Home > Library > Show > Detail > Player path (≤ 6).
FocusScope {
    id: root

    property var pages: []
    readonly property int depth: pages.length
    readonly property Item current: pages.length ? pages[pages.length - 1] : null

    // Components may load asynchronously (over HTTP when run from tools/fbx.py run).
    function _create(url, props, done) {
        var c = Qt.createComponent(Qt.resolvedUrl(url));
        function finish() {
            if (c.status === Component.Loading)
                return;
            var p = c.status === Component.Ready ? c.createObject(root, props || {}) : null;
            if (!p)
                console.error("PageStack: cannot create", url, c.errorString());
            done(p);
        }
        if (c.status === Component.Loading)
            c.statusChanged.connect(finish);
        else
            finish();
    }

    function _show(p) {
        p.visible = true;
        p.forceActiveFocus();
    }

    function push(url, props) {
        var args = props || {};
        args.stack = root;
        _create(url, args, function (p) {
            if (!p)
                return;
            if (root.current)
                root.current.visible = false;
            root.pages = root.pages.concat([p]);
            _show(p);
        });
    }

    function pop() {
        if (pages.length < 2)
            return false;
        var old = pages[pages.length - 1];
        pages = pages.slice(0, -1);
        old.destroy();
        _show(current);
        if (typeof current.activated === "function")
            current.activated();
        return true;
    }

    // Reset to a single page (e.g. after login or logout).
    function clear(url, props) {
        var old = pages;
        pages = [];
        old.forEach(function (p) { p.destroy(); });
        push(url, props);
    }

    function replace(url, props) {
        if (!pages.length)
            return push(url, props);
        var old = pages[pages.length - 1];
        pages = pages.slice(0, -1);
        old.destroy();
        push(url, props);
    }

    // Pages that must intercept Back (close a popup) accept the key themselves.
    Keys.onPressed: {
        if (event.key === Qt.Key_Back || event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace)
            event.accepted = pop();
    }
}
