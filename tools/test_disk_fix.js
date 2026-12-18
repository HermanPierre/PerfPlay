// Self-test of the offline-copy logic (Disk.qml folder names and space(), DownloadsPage.qml profile gate): node tools/test_disk_fix.js
var fs = require("fs"), path = require("path"), vm = require("vm"), assert = require("assert");

// Runs the named top-level QML functions of a file in ctx (brace counting: they are plain ES5).
function load(file, names, ctx) {
    var src = fs.readFileSync(path.join(__dirname, "..", file), "utf8");
    names.forEach(function (n) {
        var i = src.indexOf("\n    function " + n + "("), depth = 0, j;
        assert(i >= 0, n + " not found in " + file);
        for (j = src.indexOf("{", i); j < src.length; j++) {
            if (src[j] === "{") depth++;
            else if (src[j] === "}" && --depth === 0) break;
        }
        vm.runInContext(src.slice(i, j + 1), ctx);
    });
    return ctx;
}

var disk = load("app/plex/Disk.qml", ["title", "pad", "parse", "bare", "space", "convMark", "convInfo"], vm.createContext({
    Qt: { atob: function (s) { return Buffer.from(s, "base64").toString("utf8"); } },
    ensure: function (cb) { cb(null); }, fail: function (cb) { return cb; }
}));

// The folder name written by download() reads back to the same name, tag and ratingKey.
[{ type: "movie", title: "Inception", year: 2010 },
 { type: "movie", title: "...And Justice for All", year: 1979 },
 { type: "movie", title: "Film [Director's Cut]" },
 { type: "episode", grandparentTitle: ".hack//SIGN", parentIndex: 1, index: 1, title: "Role Play" },
 { type: "episode", grandparentTitle: "What If...?", parentIndex: 1, index: 12, title: "What If... Ultron Won?" }
].forEach(function (it) {
    var name = disk.title(it), p = disk.parse(name + " [abcd1234-42]");
    assert(name.charAt(0) !== ".", "leading dot hides the folder: " + name);
    assert.deepStrictEqual([p.name, p.tag, p.rk], [name, "abcd1234-42", "42"], name);
});
assert.strictEqual(disk.title({ type: "movie", title: "..." }), "Sans titre");
assert.deepStrictEqual(JSON.parse(JSON.stringify(disk.parse("Old folder"))), { name: "Old folder", tag: "", rk: "" });

// space(): the longest partition holding the folder, the first one when none does.
function b64(s) { return Buffer.from(s, "utf8").toString("base64"); }
function space(rootPath, parts) {
    var out = null;
    disk.root = b64(rootPath);
    disk.client = { storage: { disk: { read: function () { return { then: function (ok) { ok([{ partitions: parts }]); } }; } } } };
    disk.space(function (err, free) { out = err || free; });
    return out;
}
var internal = { path: b64("/Disque dur/"), free_bytes: 1 }, usb = { path: b64("/KINGSTON/"), free_bytes: 2 };
assert.strictEqual(space("/KINGSTON/PerfPlay", [internal, usb]), 2, "USB disk listed after a longer internal name");
assert.strictEqual(space("/Disque dur/Téléchargements/PerfPlay", [internal, usb]), 1);
assert.strictEqual(space("/Disque dur 2/PerfPlay", [{ path: b64("/Disque/"), free_bytes: 3 }, { path: b64("/Disque dur 2/"), free_bytes: 4 }]), 4);
assert.strictEqual(space("/Ailleurs/PerfPlay", [internal, usb]), 1, "no match keeps the first partition");

// DownloadsPage.resolve(): a Plex Home profile never gets a bare file; an account without profiles keeps it.
function resolve(profile, row, meta) {
    var out = "pending", ctx = load("app/pages/DownloadsPage.qml", ["resolve"], vm.createContext({ offline: false, Plex: {
        state: function () { return { profile: profile }; },
        metadata: function (k, cb) { meta === "refused" ? cb("Accès refusé : reconnectez-vous à Plex.") : cb(null, { ratingKey: k, title: "M" }); },
        findEpisode: function (n, cb) { cb(null, ""); }
    } }));
    ctx.resolve(row, function (it) { out = it ? it.type || "plex" : null; });
    return out;
}
var tagged = { name: "Film", ratingKey: "2001" }, untagged = { name: "Film", ratingKey: "" };
assert.strictEqual(resolve("Enfants", tagged, "refused"), null, "restricted profile refused by the server");
assert.strictEqual(resolve("Enfants", untagged), null, "profile with an unlinked copy");
assert.strictEqual(resolve("Enfants", tagged, "ok"), "plex");
assert.strictEqual(resolve("", tagged, "refused"), "local", "no Plex Home: bare file when the server fails");
assert.strictEqual(resolve("", untagged), "local");

// A converted copy's folder keeps its audio language; copies from before the language still count as converted.
var folderName = "Mr. Robot - S01E01 - eps1.0" + disk.convMark("Français (AC3 5.1)") + " [abcd1234-8440]";
assert.strictEqual(folderName, "Mr. Robot - S01E01 - eps1.0 (version Freebox, Français AC3 5.1) [abcd1234-8440]");
assert.strictEqual(JSON.stringify(disk.convInfo(folderName)), '{"lang":"Français AC3 5.1","at":27}');   // vm objects: compare as JSON
var shown = disk.parse(folderName);
assert.strictEqual(shown.tag, "abcd1234-8440");
assert.strictEqual(disk.convInfo(shown.name).lang, "Français AC3 5.1");
assert.strictEqual(shown.name.slice(0, disk.convInfo(shown.name).at), "Mr. Robot - S01E01 - eps1.0");
assert.strictEqual(JSON.stringify(disk.convInfo("Film (version Freebox) [abcd1234-1]")), '{"lang":"","at":4}');
assert.strictEqual(disk.convMark(""), " (version Freebox)");
assert.strictEqual(disk.convInfo("Film (2010) [abcd1234-1]"), null);

// convertedFor(): the converted copy stands for the original only with its one language selected.
// download(): a title already on the disk (or asked) never starts a second conversion or Freebox task.
var copyDir = b64("/Disque dur/PerfPlay/Film (version Freebox, Français) [abcd1234-9]");
var media = function (lang) { return [{ Part: [{ key: "/f", Stream: [{ streamType: 2, language: lang, selected: true }] }] }]; };
var dl = load("app/plex/Disk.qml", ["bare", "convMark", "convInfo", "convertedFor", "download"], vm.createContext({
    Qt: { atob: function (s) { return Buffer.from(s, "base64").toString("utf8"); } },
    ensure: function () { throw new Error("second download started"); },
    Plex: {
        downloadPath: function () { return copyDir; }, state: function () { return { server: { uri: "x" } }; },
        firstPart: function (it) { return it.Media[0].Part[0]; },
        selectedStream: function (p) { return p.Stream.filter(function (s) { return s.selected; })[0] || null; }
    }
}));
assert.strictEqual(dl.convertedFor({ ratingKey: "9", Media: media("Français") }), true);
assert.strictEqual(dl.convertedFor({ ratingKey: "9", Media: media("English") }), false, "English chosen after a French copy");
var again = "pending";
dl.download({ ratingKey: "9", Media: media("Français") }, function (e) { again = e; });
assert.strictEqual(again, null);
console.log("test_disk_fix: OK");
