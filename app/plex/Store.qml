import QtQuick 2.7

// Persists {clientId, userToken, server, profile} as one JSON string. Persistence on the box is undocumented, so the
// backend is the first that loads: Qt.labs.settings, then fbx.application Settings, then this object (memory).
QtObject {
    id: store

    property string json: ""
    property var backend: null

    function _backend() {
        if (backend)
            return backend;
        var sources = [
            // Old app name kept on purpose: renaming the category would drop the saved login on the box.
            'import Qt.labs.settings 1.0; Settings { category: "plex2luxe"; property string json: "" }',
            'import fbx.application 1.0; Settings { property string json: "" }'
        ];
        for (var i = 0; i < sources.length && !backend; ++i) {
            try {
                backend = Qt.createQmlObject(sources[i], store, "StoreBackend" + i);
            } catch (e) {
                console.log("Store: backend", i, "unavailable");
            }
        }
        if (!backend)
            backend = store;
        return backend;
    }

    function load() {
        var s = null;
        try {
            s = JSON.parse(_backend().json || "null");
        } catch (e) {
            console.log("Store: invalid saved state, ignored");
        }
        s = s || {};
        return { clientId: s.clientId || "", userToken: s.userToken || "", server: s.server || null,
                 profile: s.profile || "", trackPrefs: s.trackPrefs || {},
                 downloads: s.downloads || {} };
    }

    function save(obj) {
        _backend().json = JSON.stringify(obj || {});
    }
}
