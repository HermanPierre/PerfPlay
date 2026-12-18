// Self-test of the Subs.js hardening (crafted lines, karaoke stacks, entity names): node tools/test_subs_fix.js
var fs = require("fs"), path = require("path"), vm = require("vm"), assert = require("assert");
var src = fs.readFileSync(path.join(__dirname, "../app/plex/Subs.js"), "utf8").replace(/^\.pragma library/, "");
var Subs = { console: console };
vm.runInNewContext(src, Subs);

function rep(s, n) { return new Array(n + 1).join(s); }
var N = 100000, HEAD = "[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n";
var crafted = {
    "unclosed {\\ in SRT": "1\n00:00:01,000 --> 00:00:02,000\n" + rep("{\\", N) + "\n",
    "unclosed <a in SRT": "1\n00:00:01,000 --> 00:00:02,000\n" + rep("<a", N) + "\n",
    "digit run before -->": rep("1", 2 * N) + " --> 00:00:02,000\nx\n",
    "digit run in ASS Start": HEAD + "Dialogue: 0," + rep("1", 2 * N) + ",0:00:02.00,Default,,0,0,0,,x\n",
    "unclosed {\\ in ASS text": HEAD + "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,," + rep("{\\", N) + "\n"
};
Object.keys(crafted).forEach(function (k) {
    var t0 = Date.now();
    Subs.parse(crafted[k]);
    var dt = Date.now() - t0;
    assert.ok(dt < 500, k + ": " + dt + " ms (quadratic regex?)");
});

// 30 overlapping karaoke syllables: at most 3 lines on screen.
var kara = HEAD;
for (var i = 0; i < 30; ++i) kara += "Dialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,fx,{\\pos(" + i * 50 + ",50)}syl" + i + "\n";
var c = Subs.parse(kara);
assert.strictEqual(c.length, 1);
assert.strictEqual(c[0].t, "syl0\nsyl1\nsyl2");

// Entity names from Object.prototype stay as written; known ones still decode.
var e = Subs.parse("1\n00:00:01,000 --> 00:00:02,000\n&constructor; &CONSTRUCTOR; &amp;\n")[0].t;
assert.strictEqual(e, "&constructor; &CONSTRUCTOR; &");
console.log("test_subs_fix: all passed");
