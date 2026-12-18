.pragma library
// Text subtitles drawn by the app: SRT, WebVTT, ASS/SSA (Plex converts mov_text/tx3g and SAMI to SRT/VTT for us).
// The format is sniffed from the content; the Plex codec is only a hint. ES5, single pass per line. Test: node tools/test_subs.js

var MAX_CHARS = 4000000;   // a 2 h SRT is ~100 KB, a heavy ASS a few MB: beyond that, keep the start
var ENT = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " " };

// "01:02:03,456", "1:02:03.45", "02:03.456", "01:02:03" → ms, or -1.
function ms(x) {
    var m = /(?:(\d{1,9}):)?(\d{1,9}):(\d{1,9})(?:[.,](\d{1,9}))?/.exec(x);   // bounded: \d+ backtracks quadratically on a long digit run
    if (!m) return -1;
    return ((+m[1] || 0) * 3600 + +m[2] * 60 + +m[3]) * 1000 + (m[4] ? +(m[4] + "00").slice(0, 3) : 0);
}

function entities(t) {
    return t.indexOf("&") < 0 ? t : t.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, function (all, e) {
        var k = e.toLowerCase();
        if (e.charAt(0) !== "#") return ENT.hasOwnProperty(k) ? ENT[k] : all;   // not "&constructor;" from Object.prototype
        var n = e.charAt(1) === "x" || e.charAt(1) === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
        return n > 0 && n < 0x10000 ? String.fromCharCode(n) : "";
    });
}

// Numpad alignment (\an, ASS styles) or SSA legacy (\a, v4 styles: 5-7 = top) → true when drawn at the top.
function topAlign(n, legacy) { return legacy ? n >= 5 && n <= 7 : n >= 7 && n <= 9; }

// ASS/SSA text with {overrides}: drops drawings (\p1..\p0), reads alignment and \pos; c.top is set in place.
function assText(raw, c, playResY) {
    var out = "", draw = 0, last = 0, re = /\{([^{}]*)\}/g, m, a;
    while ((m = re.exec(raw))) {
        if (!draw) out += raw.slice(last, m.index);
        last = re.lastIndex;
        var o = m[1];
        if (o.indexOf("\\") < 0) continue;   // {a comment}
        if ((a = /\\an(\d)/.exec(o))) c.top = topAlign(+a[1], false);
        else if ((a = /\\a(\d+)/.exec(o))) c.top = topAlign(+a[1], true);
        if ((a = /\\pos\(\s*[-\d.]+\s*,\s*([-\d.]+)/.exec(o))) c.top = +a[1] < playResY / 2;
        if ((a = /\\p(\d+)/.exec(o))) draw = +a[1];
    }
    if (!draw) out += raw.slice(last);
    return out.replace(/\\[Nn]/g, "\n").replace(/\\h/g, " ");
}

// SRT/VTT markup: <i> <b> <u> <font> <c.x> <v Name> <00:01.000> and stray {\an8}-style tags (sets c.top).
function htmlText(raw, c) {
    if (raw.indexOf("{") >= 0)
        raw = raw.replace(/\{\\([^{}]*)\}/g, function (all, o) {
            var a = /an(\d)/.exec(o) || /^a(\d+)/.exec(o);
            if (a) c.top = topAlign(+a[1], a[0].charAt(1) !== "n");
            return "";
        });
    raw = raw.replace(/\\N/g, "\n");
    return raw.indexOf("<") < 0 ? raw : raw.replace(/<br\s*\/?>/gi, "\n").replace(/<\/?(?:[a-z][^<>]*|\d+:[\d:.]+)>/gi, "");
}

function finish(c, text) {
    var lines = entities(text).split("\n"), keep = [];
    for (var i = 0; i < lines.length; ++i) {
        var l = lines[i].replace(/\s+/g, " ").trim();
        if (l) keep.push(l);
    }
    c.t = keep.join("\n");
    return c;
}

function parseArrows(lines, out) {
    var cur = null, body = [];
    function flush() {
        if (cur) out.push(finish(cur, htmlText(body.join("\n"), cur)));
        cur = null;
        body = [];
    }
    for (var i = 0; i < lines.length; ++i) {
        var l = lines[i], arrow = l.indexOf("-->");
        if (arrow >= 0) {
            var s = ms(l.slice(0, arrow)), rest = l.slice(arrow + 3), e = ms(rest);
            if (s >= 0 && e >= 0) {
                if (cur && body.length && /^\s*\d+\s*$/.test(body[body.length - 1])) body.pop();   // index of a cue with no blank line before it
                flush();
                cur = { s: s, e: e, t: "", top: false };
                var line = /line:\s*(-?\d+(?:\.\d+)?)(%?)/.exec(rest);   // WebVTT cue setting
                if (line) cur.top = line[2] ? +line[1] < 50 : +line[1] >= 0;
                continue;
            }
        }
        if (!l.trim()) flush();
        else if (cur) body.push(l);
    }
    flush();
}

function parseAss(lines, out) {
    var section = "", fmt = null, styleFmt = null, styles = {}, legacy = false, playResY = 288;
    for (var i = 0; i < lines.length; ++i) {
        var l = lines[i], c0 = l.charAt(0);
        if (c0 === "[") {
            section = l.trim().toLowerCase();
            legacy = section === "[v4 styles]";
            continue;
        }
        if (c0 === ";" || c0 === "!" || l.indexOf(":") < 0) continue;
        var colon = l.indexOf(":"), key = l.slice(0, colon).trim().toLowerCase(), val = l.slice(colon + 1);
        if (key === "playresy") playResY = +val || playResY;
        else if (key === "format") {
            var f = val.split(",").map(function (x) { return x.trim().toLowerCase(); });
            if (section === "[events]") fmt = f; else styleFmt = f;
        } else if (key === "style" && styleFmt) {
            var st = val.split(","), ai = styleFmt.indexOf("alignment"), ni = styleFmt.indexOf("name");
            if (ai >= 0 && ni >= 0 && ai < st.length) styles[st[ni].trim()] = topAlign(+st[ai], legacy);
        } else if (key === "dialogue") {
            var fields = fmt || ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"];
            var parts = [], pos = 0;
            for (var k = 0; k < fields.length - 1; ++k) {   // the last field (Text) keeps its commas
                var comma = val.indexOf(",", pos);
                if (comma < 0) break;
                parts.push(val.slice(pos, comma));
                pos = comma + 1;
            }
            parts.push(val.slice(pos));
            var get = function (name) { var x = fields.indexOf(name); return x >= 0 && x < parts.length ? parts[x] : ""; };
            var c = { s: ms(get("start")), e: ms(get("end")), t: "", top: !!styles[get("style").trim()] };
            if (c.s >= 0 && c.e >= 0) out.push(finish(c, assText(get("text"), c, playResY)));
        }
    }
}

// Overlaps (signs + dialogue, Aegisub layers, karaoke copies) become one cue per time span; same text once.
function flatten(cues) {
    cues = cues.filter(function (c) { return c.t && c.e > c.s; });
    cues.forEach(function (c, i) { c.o = i; });
    cues.sort(function (a, b) { return a.s - b.s || a.o - b.o; });
    var times = [], i, j;
    for (i = 0; i < cues.length; ++i) times.push(cues[i].s, cues[i].e);
    times.sort(function (a, b) { return a - b; });
    var out = [], active = [], next = 0;
    for (i = 0; i < times.length; ++i) {
        var t = times[i];
        if (i && t === times[i - 1]) continue;
        active = active.filter(function (c) { return c.e > t; });
        while (next < cues.length && cues[next].s <= t) active.push(cues[next++]);
        if (!active.length) continue;
        var end = Infinity, texts = [], top = true;
        for (j = 0; j < active.length; ++j) {
            end = Math.min(end, active[j].e);
            // 3 at most: karaoke fx (one event per syllable) would fill the screen; keeps the earliest, a late translation can drop
            if (texts.length < 3 && texts.indexOf(active[j].t) < 0) texts.push(active[j].t);
            top = top && active[j].top;
        }
        if (next < cues.length) end = Math.min(end, cues[next].s);
        var txt = texts.join("\n"), prev = out[out.length - 1];
        if (prev && prev.e === t && prev.t === txt && prev.top === top) prev.e = end;
        else out.push({ s: t, e: end, t: txt, top: top });
    }
    return out;
}

// → [{s, e, t, top}] sorted, never overlapping. Never throws: bad input gives [].
function parse(text, codecHint) {
    try {
        text = String(text || "");
        if (text.length > MAX_CHARS) text = text.slice(0, MAX_CHARS);
        var lines = text.replace(/^\uFEFF/, "").split(/\r\n|\r|\n/), out = [];
        var ass = /^\s*\[Script Info\]/i.test(text) || (text.indexOf("-->") < 0
            && (/^\[Events\]|^Dialogue:/im.test(text) || /^(ass|ssa)$/i.test(codecHint || "")));
        if (ass) parseAss(lines, out); else parseArrows(lines, out);
        return flatten(out);
    } catch (e) {
        console.log("Subs: parse error", e);
        return [];
    }
}

// Text to show at ms → {t ("" = nothing), top, i}. Pass i back as hint: sequential playback is O(1).
function at(cues, now, hint) {
    var n = cues ? cues.length : 0, i = hint >= 0 && hint < n ? hint : 0;
    function fits(k) { return k < n && cues[k].s <= now && (k + 1 >= n || cues[k + 1].s > now); }
    if (!fits(i)) {
        if (fits(i + 1)) ++i;
        else {
            var lo = 0, hi = n - 1;
            i = -1;
            while (lo <= hi) {
                var mid = (lo + hi) >> 1;
                if (cues[mid].s <= now) { i = mid; lo = mid + 1; } else hi = mid - 1;
            }
        }
    }
    var c = i >= 0 ? cues[i] : null;
    return c && now < c.e ? { t: c.t, top: c.top, i: i } : { t: "", top: false, i: Math.max(i, 0) };
}
