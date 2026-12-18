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
    property var tried: ({})        // folders from before the [tag] already looked up on Plex this session
    property var sizes: ({})        // bytes of ready copies by path: a finished copy never changes size
    property var adding: ({})       // tags whose converted file is being handed to the Freebox (step())
    readonly property bool available: typeof Shell !== "undefined"
    // While a copy is still coming, list() each minute turns its badge from yellow to blue once done. Only once
    // ensure() worked (Home's sync, a page): a refused Freebox must not be asked again every minute.
    property Timer poll: Timer {
        interval: 60000
        repeat: true
        running: disk.available && disk.root !== ""
        onTriggered: if (Object.keys(Plex.state().downloading).length) disk.list(function () {})
    }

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
                // To debug, add http_transaction_factory: Http.Transaction.debug_factory: it logs every exchange with the
                // JSON error_code (the SDK otherwise reduces any refusal to "Forbidden") but also the session token.
                authz = new FreeboxOSAuth.Client({ app_token: ret.id });
                var c = new FreeboxOS.Client({ base_url: "http://mafreebox.freebox.fr/api/v4", suffix: "",
                                               http_transaction_factory: authz.http_transaction_factory });
                c.add("downloads", { suffix: "/" });   // GET /downloads needs the slash (404 without); sub-resources keep theirs
                c.downloads.add("config", { suffix: "/" });
                c.downloads.add("add", { "content-type": "application/x-www-form-urlencoded" });   // last: replaces .add (rest.js)
                c.add("fs");
                c.fs.add("ls");
                c.fs.add("mkdir", { suffix: "/" });
                c.fs.add("rm", { suffix: "/" });
                c.add("storage");
                c.storage.add("disk", { suffix: "/" });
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
        return t.replace(/[\/\\:*?"<>|]/g, " ").replace(/^[\s.]+/, "").trim() || "Sans titre";   // a leading "." would hide the folder in list()
    }
    // Reads back title(item) + " [tag]" (tag = Plex.downloadTag(ratingKey)); tests: node tools/test_disk_fix.js
    function parse(name) { var m = name.match(/^(.*) \[(\w+-(\d+))\]$/); return m ? { name: m[1], tag: m[2], rk: m[3] } : { name: name, tag: "", rk: "" }; }
    function pad(n) { n = parseInt(n, 10) || 0; return n < 10 ? "0" + n : "" + n; }
    function bare(b64) { try { return Qt.atob(b64).replace(/\/+$/, ""); } catch (e) { return b64; } }
    function sizeText(bytes) {
        return bytes >= 1073741824 ? (bytes / 1073741824).toFixed(1).replace(".", ",") + " Go"
             : bytes > 0 ? Math.max(1, Math.round(bytes / 1048576)) + " Mo" : "";
    }

    // item: full Plex metadata (Media/Part). The Freebox Server fetches the original file from the Plex server, or the
    // copy Plex converts first when the box cannot play the original (HEVC, 10-bit, audio not first...): step().
    function download(item, cb) {
        var part = (((item.Media || [])[0] || {}).Part || [])[0], srv = Plex.state().server;
        if (!part || !part.key || !srv) return cb("Fichier introuvable");
        if (Plex.downloadPath(item.ratingKey)) return cb(null);   // already asked: status() shows where it is
        var tag = Plex.downloadTag(item.ratingKey), path = "", conv = !!tag && !Plex.boxCanPlay(item, true);
        var a = conv ? Plex.selectedStream(part, 2) : null;   // the one audio track Plex keeps in the converted copy
        ensure(function (err) {
            if (err) return cb(err);
            // The Plex queue first, so a server without it leaves no empty folder behind.
            (conv ? Plex.convert : function (it, next) { next(null, null); })(item, function (e, c) {
                if (e) return cb(e);
                // " [tag]" links the folder back to its Plex item (player menus, local file preferred from the library).
                folder(root, title(item) + (c ? convMark(a && (a.language || a.displayTitle)) : "") + (tag ? " [" + tag + "]" : "")).then(function (dir) {
                    path = dir;
                    if (c) return null;   // step() adds the task once Plex has converted the file
                    // shortcut: the server token sits in the task until list() deletes it once done (a failed task: until its row is deleted); use a /security/token delegation token once checked on a real PMS.
                    return client.downloads.add.create({ download_url: srv.uri + part.key + "?download=1&X-Plex-Token=" + srv.token,
                                                         download_dir: dir });
                }).then(function () {
                    var map = Plex.state().downloads, cv = Plex.state().conversions;
                    if (tag) map[tag] = path;
                    Plex.setDownloads(map);
                    Plex.setDownloading(tag, true);
                    if (c) { cv[tag] = c; Plex.setConversions(cv); }
                    cb(null);
                    keepSubs(item, path);
                }, function (e2) {
                    if (c) Plex.endConversion(c);
                    fail(cb)(e2);
                });
            });
        });
    }

    // The text subtitles go with the copy, one "Sous-titres - <label> [<stream id>]" folder each ("+": the one selected
    // when downloading), so they play without the Plex server; best effort, a failure only logs.
    function keepSubs(item, dir) {
        Plex.subtitleFiles(item, function (subs) {
            subs.forEach(function (s) {
                var name = "Sous-titres - " + String(s.label).replace(/[\/\\:*?"<>|\[\]]/g, " ").replace(/\s+/g, " ").trim();
                folder(dir, name + " [" + s.id + (s.chosen ? "+" : "") + "]").then(function (sd) {
                    return client.downloads.add.create({ download_url: s.url, download_dir: sd });
                }).fail(function () { console.log("Disk: subtitle", s.id, "not added"); });
            });
        });
    }

    // cb([{id, label, chosen, path}]) of the subtitles kept in a copy's folder (keepSubs), [] if none or no disk.
    function subs(dirPath, cb) {
        ensure(function (err) {
            if (err) return cb([]);
            client.fs.ls(dirPath).read().then(function (files) {
                cb((files || []).map(function (f) {
                    var m = f.type === "dir" && f.name.match(/^Sous-titres - (.*) \[(\d+)(\+?)\]$/);
                    return m ? { id: m[2], label: m[1], chosen: !!m[3], path: f.path } : null;
                }).filter(function (x) { return x; }));
            }, function () { cb([]); });
        });
    }

    // cb(text, "" if unreadable) of a kept subtitle (a subs() path), through a 10 min share link like the video.
    function subText(subPath, cb) {
        ensure(function (err) {
            if (err) return cb("");
            client.fs.ls(subPath).read().then(function (files) {
                var f = (files || []).filter(function (x) { return x.type === "file"; })[0];
                if (!f) return new Rest.Failure("file", "Sous-titre pas encore téléchargé");
                return client.share_link.create({ path: f.path, expire: Math.floor(Date.now() / 1000) + 600 });
            }).then(function (s) {
                var left = shareUrls(s);
                var next = function () {
                    var u = left.shift();
                    if (!u) return cb("");
                    var x = new XMLHttpRequest();
                    x.onreadystatechange = function () {
                        if (x.readyState !== XMLHttpRequest.DONE) return;
                        if (x.status === 200 && x.responseText) cb(x.responseText); else next();
                    };
                    x.open("GET", u);
                    x.send();
                };
                next();
            }, function () { cb(""); });
        });
    }

    // Copy that Plex converts for the box: cb(state) "conversion NN %" or "error" while Plex works, null once the
    // Freebox has the file (the task states apply). Hands the file to the Freebox when ready, frees it on Plex after.
    // shortcut: a conversion only advances while a page polls it (detail page, menu, Téléchargements); add a timer in
    // main.qml if waiting for the next visit bothers.
    function step(tag, task, cb) {
        var cv = Plex.state().conversions, c = cv[tag];
        if (!c) return cb(null);
        if (c.dl) {
            // No task: done and cleared by list(), or deleted; a task list older than the hand-over can miss it, hence 1 min.
            if (task ? task.status === "done" : Date.now() - c.dl > 60000) {
                Plex.endConversion(c);
                delete cv[tag];
                Plex.setConversions(cv);
            }
            return cb(null);
        }
        Plex.conversion(c, function (err, st, pct) {
            if (Plex.state().conversions[tag] !== c) return cb(null);   // deleted meanwhile
            if (c.dl || adding[tag]) return cb("0 %");                 // another poll handed it over
            if (err) return cb("conversion " + (c.pct || 0) + " %");    // a missed poll is not a failure
            if (st === "error" || st === "expired") return cb("error");
            c.pct = pct;
            if (st !== "available") return cb("conversion " + pct + " %");
            adding[tag] = true;
            client.downloads.add.create({ download_url: Plex.conversionUrl(c), download_dir: Plex.state().downloads[tag] })
                .then(function () {
                    delete adding[tag];
                    c.dl = Date.now();
                    Plex.setConversions(Plex.state().conversions);
                    cb("0 %");
                }, function (e) {
                    delete adding[tag];
                    fail(function (m) { console.log("Disk: converted file not added:", m); cb("error"); })(e);
                });
        });
    }

    // " (version Freebox, Français)" after the title: a copy Plex converted for the box (H.264), with the one audio
    // language it kept. convInfo(folder name, with or without " [tag]") -> {lang, at: index of the mark} or null.
    function convMark(lang) {
        lang = String(lang || "").replace(/[\/\\:*?"<>|()\[\],]/g, " ").replace(/\s+/g, " ").trim();
        return " (version Freebox" + (lang ? ", " + lang : "") + ")";
    }
    function convInfo(name) {
        var m = String(name).match(/ \(version Freebox(?:, ([^)]*))?\)(?: \[[^\]]*\])?$/);
        return m ? { lang: m[1] || "", at: m.index } : null;
    }
    function convertedCopy(rk) { return !!convInfo(bare(Plex.downloadPath(rk))); }
    function convertedFor(item) {
        var c = convInfo(bare(Plex.downloadPath(item.ratingKey))), a = Plex.selectedStream(Plex.firstPart(item), 2);
        return !!c && (!a || convMark(a.language || a.displayTitle) === convMark(c.lang));
    }

    // cb(err, [{name, path, info, bytes, taskId, tag, ratingKey}]): info "" = ready, else progress or error text; taskId -1
    // when no download runs; ratingKey "" unless the copy comes from the current server. Deletes finished tasks (the files
    // stay) so the Plex token does not linger in Freebox OS, and resyncs Plex.downloadPath() with the disk.
    function list(cb) {
        ensure(function (err) {
            if (err) return cb(err, []);
            var tasks = [], cvBefore = Object.keys(Plex.state().conversions);
            client.downloads.read().then(function (t) {
                tasks = t || [];
                var top = bare(root) + "/";
                tasks.forEach(function (x) {   // subtitle tasks (one folder deeper): their url holds the token, like the video's
                    var d = bare(x.download_dir || "");
                    if (d.indexOf(top) === 0 && d.slice(top.length).indexOf("/") > 0 && (x.status === "done" || x.status === "error"))
                        client.downloads(x.id).destroy();
                });
                return client.fs.ls(root).read();
            }).then(function (files) {
                var tags = {}, taskOf = {};
                var out = (files || []).filter(function (f) { return f.type === "dir" && f.name.charAt(0) !== "."; }).map(function (f) {
                    var t = tasks.filter(function (x) { return x.download_dir && bare(x.download_dir) === bare(f.path); })[0];
                    taskOf[f.path] = t;
                    if (t && t.status === "done") client.downloads(t.id).destroy();
                    var busy = !!t && t.status !== "done", p = parse(f.name);
                    if (p.tag) tags[p.tag] = f.path;
                    return { name: p.name, tag: p.tag, ratingKey: p.tag === Plex.downloadTag(p.rk) ? p.rk : "",
                             path: f.path, taskId: busy ? t.id : -1, bytes: busy ? (t.size || 0) : 0,
                             info: !busy ? "" : t.status === "error" ? "Erreur (" + (t.error || "?") + ")"
                                 : dlText(Math.floor((t.rx_pct || 0) / 100) + " %", !!convInfo(f.name)) };
                });
                var cv = Plex.state().conversions, gone = cvBefore.filter(function (t) { return cv[t] && !tags[t]; });
                gone.forEach(function (t) { Plex.endConversion(cv[t]); delete cv[t]; });
                if (gone.length) Plex.setConversions(cv);
                var old = Plex.state().downloads, here = {};
                (files || []).forEach(function (f) { here[bare(f.path)] = true; });
                for (var k in old) if (!tags[k] && here[bare(old[k])]) tags[k] = old[k];   // folders linked by name below
                if (JSON.stringify(tags) !== JSON.stringify(old)) Plex.setDownloads(tags);
                out.forEach(function (x) {
                    if (x.tag || tried[x.path]) return;
                    tried[x.path] = true;
                    Plex.findEpisode(x.name, function (e, rk) {
                        var map = Plex.state().downloads, t = Plex.downloadTag(rk);
                        if (!t || map[t]) return;
                        map[t] = x.path;
                        Plex.setDownloads(map);
                    });
                });
                // Ready titles: size = their files (one small listing each, LAN only).
                var left = out.length + 1, settle = function () {
                    if (--left) return;
                    var busy = {}, was = Plex.state().downloading;   // yellow badge: still coming, not failed
                    out.forEach(function (x) { if (x.tag && x.info && x.info.indexOf("Erreur") !== 0) busy[x.tag] = true; });
                    for (var k in was) if (!busy[k]) Plex.setDownloading(k, false);
                    for (k in busy) Plex.setDownloading(k, true);
                    cb(null, out);
                };
                out.forEach(function (x) {
                    if (x.tag && Plex.state().conversions[x.tag])
                        return step(x.tag, taskOf[x.path], function (s) {
                            if (s) x.info = s === "error" ? "Erreur (conversion Plex)"
                                : /^conversion/.test(s) ? s.replace(/^conversion/, "Conversion par Plex :") : dlText(s, true);
                            settle();
                        });
                    if (x.taskId >= 0) return settle();
                    if (sizes[x.path]) { x.bytes = sizes[x.path]; return settle(); }
                    client.fs.ls(x.path).read().then(function (inner) {
                        x.bytes = (inner || []).reduce(function (n, f) { return n + (f.type === "file" ? (f.size || 0) : 0); }, 0);
                        if (x.bytes) sizes[x.path] = x.bytes;   // 0 = folder made but task not added yet: ask again
                        settle();
                    }, settle);
                });
                settle();
            }, function (e) { fail(function (m) { cb(m, []); })(e); });
        });
    }

    // cb(err, freeBytes, totalBytes) of the partition holding the PerfPlay folder.
    function space(cb) {
        ensure(function (err) {
            if (err) return cb(err);
            client.storage.disk.read().then(function (disks) {
                var want = bare(root) + "/", best = null;
                (disks || []).forEach(function (d) {
                    (d.partitions || []).forEach(function (pt) {
                        var path = bare(pt.path || ""), hit = !!path && want.indexOf(path + "/") === 0;
                        // first partition as fallback, replaced by the longest one that holds the folder
                        if (!best || (hit && (!best.hit || path.length > best.path.length)))
                            best = { path: path, hit: hit, free: pt.free_bytes || 0, total: pt.total_bytes || 0 };
                    });
                });
                if (best) cb(null, best.free, best.total); else cb("disque introuvable");
            }, fail(cb));
        });
    }

    // Stops a running download, then deletes the title folder (Freebox OS removes it in the background).
    function remove(x, cb) {
        ensure(function (err) {
            if (err) return cb(err);
            var rm = function () { return client.fs.rm.create({ files: [x.path] }); }, map = Plex.state().downloads;
            var cv = Plex.state().conversions;
            if (x.tag && cv[x.tag]) {
                Plex.endConversion(cv[x.tag]);
                delete cv[x.tag];
                Plex.setConversions(cv);
            }
            if (x.tag) delete map[x.tag];
            delete sizes[x.path];
            Plex.setDownloads(map);
            (x.taskId >= 0 ? client.downloads(x.taskId).destroy().then(rm, rm) : rm()).then(function () { cb(null); }, fail(cb));
        });
    }

    // cb(err, [urls]) for the video in a title folder: a 6 h share link (MediaPlayer cannot send the Freebox auth header).
    function urls(dirPath, cb) {
        ensure(function (err) {
            if (err) return cb(err, []);
            client.fs.ls(dirPath).read().then(function (files) {
                var v = (files || []).filter(function (f) { return f.type === "file"; })
                                     .sort(function (a, b) { return (b.size || 0) - (a.size || 0); })[0];
                if (!v) return new Rest.Failure("file", "Fichier pas encore téléchargé");
                return client.share_link.create({ path: v.path, expire: Math.floor(Date.now() / 1000) + 6 * 3600 });
            }).then(function (s) {
                var out = shareUrls(s);
                console.log("Disk: share link candidates", out.length);
                cb(null, out);
            }, function (e) { fail(function (m) { cb(m, []); })(e); });
        });
    }

    // URLs of a share link: LAN addresses first (they work without internet), the public URL last (seen working on the box).
    function shareUrls(s) {
        var out = [], lan = "http://mafreebox.freebox.fr";
        var m = String(s.fullurl || "").match(/^https?:\/\/[^\/]+(\/.*)$/);
        if (m) out.push(lan + m[1]);
        out.push(lan + "/share/" + s.token + "/" + encodeURIComponent(s.name || ""));
        out.push(lan + "/api/v4/share/" + s.token + "/");
        if (s.fullurl) out.push(s.fullurl);
        return out;
    }

    // Téléchargements text of a running download; conv: the file Plex converted for the box.
    function dlText(pct, conv) { return (conv ? "Téléchargement du fichier converti : " : "Téléchargement : ") + pct; }

    // cb(state) of Plex item rk on the disk: "" not there, "ready", "NN %" downloading ("converti NN %": the converted
    // file), "conversion NN %" (Plex converts it first), "error".
    function status(rk, cb) {
        var path = available ? Plex.downloadPath(rk) : "";
        if (!path) return cb("");
        ensure(function (err) {
            if (err) return cb("ready");
            client.downloads.read().then(function (t) {
                var x = (t || []).filter(function (x) { return x.download_dir && bare(x.download_dir) === bare(path); })[0];
                step(Plex.downloadTag(rk), x, function (s) {
                    s = s || (!x || x.status === "done" ? "ready" : x.status === "error" ? "error" : Math.floor((x.rx_pct || 0) / 100) + " %");
                    Plex.setDownloading(Plex.downloadTag(rk), /%$/.test(s));
                    cb(/^\d+ %$/.test(s) && convertedCopy(rk) ? "converti " + s : s);
                });
            }, function () { cb("ready"); });
        });
    }

    // Menu/button text for a status() state; bytes = file size for the "download" offer.
    function label(state, bytes) {
        return state === "ready" ? "Téléchargé sur la Freebox"
             : state === "error" ? "Échec du téléchargement : voir Téléchargements"
             : state.indexOf("conversion") === 0 ? "Conversion par Plex : " + state.slice(11)
             : state.indexOf("converti ") === 0 ? "Téléchargement du fichier converti : " + state.slice(9)
             : state ? "Téléchargement : " + state
             : "Télécharger sur la Freebox" + (bytes ? "  ·  " + sizeText(bytes) : "");
    }

    // cb([urls]) of Plex item rk's offline copy once fully downloaded, [] otherwise (the caller plays from Plex).
    function localFor(rk, cb) {
        status(rk, function (st) {
            if (st !== "ready") return cb([]);
            urls(Plex.downloadPath(rk), function (e, u) { cb(e ? [] : u); });
        });
    }
}
