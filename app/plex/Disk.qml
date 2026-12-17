import QtQuick 2.7
import fbx.application 1.0
import fbx.async 1.0
import fbx.web 1.0
import "Plex.js" as Plex

// Offline copies on the Freebox Server disk (Freebox OS API, permissions downloader + explorer, as in Free's
// freeboxos_dl / freeboxos_ls samples): one folder per title in <download dir>/PerfPlay/.
// Box only: Shell does not exist on the desktop. Callbacks are cb(err, ...), err a French message.
QtObject {
    id: disk

    property var client: null
    property string root: ""        // base64 path of the PerfPlay folder, "" until ensure() succeeded
    property var waiting: []
    readonly property bool available: typeof Shell !== "undefined"

    function fail(cb) {
        return function (e) { cb(String((e && (e.message || e.value)) || e || "erreur Freebox")); };
    }

    function ensure(cb) {
        if (root) return cb(null);
        waiting.push(cb);
        if (waiting.length > 1) return;
        var done = function (err) {
            var w = waiting;
            waiting = [];
            w.forEach(function (f) { f(err); });
        };
        if (typeof Shell === "undefined") return done("Disque Freebox indisponible ici");
        // The Player asks the user to allow PerfPlay on the Freebox Server. Seen on the box: "explorer, downloader"
        // (doc format, with a space) only granted explorer, so no space, then downloader alone if still missing.
        var authz = null, step = "autorisation";
        var connect = function (perms) {
            step = "autorisation";
            return Shell.request("gw_authz_query", { permissions: perms }).then(function (ret) {
                ret = ret || {};
                console.log("Disk: asked", perms, "granted:", JSON.stringify(ret.permissions || {}));
                step = "session";
                // Debug transactions print each Freebox OS exchange (status + JSON error_code) in the box logs:
                // the SDK otherwise reduces every refusal to "Forbidden".
                authz = new FreeboxOSAuth.Client({ app_token: ret.id, http_transaction_factory: Http.Transaction.debug_factory });
                var c = new FreeboxOS.Client({ base_url: "http://mafreebox.freebox.fr/api/v4", suffix: "",
                                               http_transaction_factory: authz.http_transaction_factory });
                c.add("downloads", { suffix: "/" });   // GET /downloads needs the slash (404 without); sub-resources keep theirs
                c.downloads.add("config", { suffix: "/" });
                c.downloads.add("add", { "content-type": "application/x-www-form-urlencoded" });   // last: replaces .add (rest.js)
                c.add("fs");
                c.fs.add("ls");
                c.fs.add("mkdir", { suffix: "/" });
                c.add("share_link", { suffix: "/" });
                client = c;
                return c.downloads.config.read();
            });
        };
        var noDownloader = function () { return authz && authz.permissions && authz.permissions.downloader === false; };
        connect("downloader,explorer").fail(function (e) {
            if (!noDownloader()) return e;
            console.log("Disk: downloader not granted, asking for it alone");
            return connect("downloader");
        }).then(function (conf) {
            console.log("Disk: session permissions:", JSON.stringify(authz.permissions));
            step = "dossier";
            return folder(conf.download_dir, "PerfPlay");
        }).then(function (path) {
            root = path;
            done(null);
        }, function (e) {
            console.log("Disk: failed at", step, "value:", e && e.value, "message:", e && e.message,
                        "permissions:", authz ? JSON.stringify(authz.permissions) : "-");
            if (noDownloader())
                return done("la Freebox n'a pas donné le droit « Téléchargements » à PerfPlay. Sur mafreebox.freebox.fr : "
                            + "Paramètres de la Freebox > Gestion des accès > Applications > PerfPlay, coche « Téléchargements ».");
            if (authz && authz.permissions && authz.permissions.explorer === false)
                return done("la Freebox n'a pas donné le droit « Fichiers » à PerfPlay. Sur mafreebox.freebox.fr : "
                            + "Paramètres de la Freebox > Gestion des accès > Applications > PerfPlay, coche « Fichiers ».");
            fail(function (m) { done(step + " : " + m); })(e);
        });
    }

    // Base64 path of parent/name, created if missing (mkdir fails with destination_conflict when it exists).
    function folder(parent, name) {
        var find = function () {
            return client.fs.ls(parent).read().then(function (files) {
                var f = (files || []).filter(function (x) { return x.type === "dir" && x.name === name; })[0];
                return f ? f.path : new Rest.Failure("dir", "Dossier introuvable sur le disque Freebox");
            });
        };
        return client.fs.mkdir.create({ parent: parent, dirname: name }).then(find, find);
    }

    function title(item) {
        var t = item.type === "episode"
            ? (item.grandparentTitle || "") + " - S" + pad(item.parentIndex) + "E" + pad(item.index) + " - " + (item.title || "")
            : (item.title || "") + (item.year ? " (" + item.year + ")" : "");
        return t.replace(/[\/\\:*?"<>|]/g, " ").trim() || "Sans titre";
    }
    function pad(n) { n = parseInt(n, 10) || 0; return n < 10 ? "0" + n : "" + n; }

    // item: full Plex metadata (Media/Part). The Freebox Server fetches the original file from the Plex server.
    function download(item, cb) {
        var part = (((item.Media || [])[0] || {}).Part || [])[0], srv = Plex.state().server;
        if (!part || !part.key || !srv) return cb("Fichier introuvable");
        ensure(function (err) {
            if (err) return cb(err);
            folder(root, title(item)).then(function (dir) {
                // shortcut: the profile's server token sits in the task until list() deletes the finished task.
                return client.downloads.add.create({ download_url: srv.uri + part.key + "?download=1&X-Plex-Token=" + srv.token,
                                                     download_dir: dir });
            }).then(function () { cb(null); }, fail(cb));
        });
    }

    // cb(err, [{name, path, info}]): info "" = ready, else progress or error text. Deletes finished tasks
    // (the files stay) so the Plex token does not linger in Freebox OS.
    function list(cb) {
        ensure(function (err) {
            if (err) return cb(err, []);
            var tasks = [];
            client.downloads.read().then(function (t) {
                tasks = t || [];
                return client.fs.ls(root).read();
            }).then(function (files) {
                var bare = function (b64) { try { return Qt.atob(b64).replace(/\/+$/, ""); } catch (e) { return b64; } };
                cb(null, (files || []).filter(function (f) { return f.type === "dir" && f.name.charAt(0) !== "."; }).map(function (f) {
                    var t = tasks.filter(function (x) { return x.download_dir && bare(x.download_dir) === bare(f.path); })[0];
                    if (t && t.status === "done") client.downloads(t.id).destroy();
                    var state = !t || t.status === "done" ? ""
                        : t.status === "error" ? "Erreur (" + (t.error || "?") + ")"
                        : Math.floor((t.rx_pct || 0) / 100) + " %";
                    return { name: f.name, path: f.path, info: state };
                }));
            }, function (e) { fail(function (m) { cb(m, []); })(e); });
        });
    }

    // cb(err, [urls]) for the video in a title folder: a 6 h share link (MediaPlayer cannot send the Freebox auth
    // header), the public URL first, then the same path on the Freebox LAN address (works without internet?).
    function urls(dirPath, cb) {
        ensure(function (err) {
            if (err) return cb(err, []);
            client.fs.ls(dirPath).read().then(function (files) {
                var v = (files || []).filter(function (f) { return f.type === "file"; })
                                     .sort(function (a, b) { return (b.size || 0) - (a.size || 0); })[0];
                if (!v) return new Rest.Failure("file", "Fichier pas encore téléchargé");
                return client.share_link.create({ path: v.path, expire: Math.floor(Date.now() / 1000) + 6 * 3600 });
            }).then(function (s) {
                var out = [], lan = "http://mafreebox.freebox.fr";
                if (s.fullurl) {
                    out.push(s.fullurl);
                    var m = String(s.fullurl).match(/^https?:\/\/[^\/]+(\/.*)$/);
                    if (m) out.push(lan + m[1]);
                }
                out.push(lan + "/share/" + s.token + "/" + encodeURIComponent(s.name || ""));
                out.push(lan + "/api/v4/share/" + s.token + "/");
                console.log("Disk: share link candidates", out.length);
                cb(null, out);
            }, function (e) { fail(function (m) { cb(m, []); })(e); });
        });
    }
}
