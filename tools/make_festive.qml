import QtQuick 2.7
import QtQuick.Window 2.2

// Draws the Christmas bitmaps into app/images/ (offline; run again only to change them):
//   /opt/homebrew/opt/qt@5/bin/qmlscene tools/make_festive.qml
// garland-a.png / garland-b.png: a fine gold filet along the top edge with faceted gold stars on threads, like a
// jeweller's window; two glint states that Festive.qml swaps (a few stars catch the light, then others).
// joyeux-noel.png: "JOYEUX NOËL" in spaced Didot capitals, champagne gold, between two fading hairlines.
// Didot is a macOS font, so the title is baked here, not live text.
// Everything is drawn at 1.5x and shown at 1/1.5 in QML: 1:1 on a 1080p screen (UiScaler 720 -> 1080).
// The garland stays 1841 px wide, under the 2048 px texture limit of old GPUs.
Window {
    id: w
    width: 1900
    height: 200
    visible: true
    color: "#00000000"

    readonly property real s: 1.5
    readonly property int gw: 1227     // logical width = app window width
    readonly property int gh: 28       // logical height of the band
    readonly property real lineY: 1.5
    // Symmetric composition: x (fraction of the width), thread length, star radius, glint state (0 a, 1 b).
    readonly property var stars: [
        [0.07, 6, 4.5, 1], [0.19, 12, 6.0, 0], [0.31, 4, 4.0, 1], [0.5, 5, 7.5, 0],
        [0.69, 4, 4.0, 1], [0.81, 12, 6.0, 0], [0.93, 6, 4.5, 1]
    ]
    // Snowflakes: x (fraction), y, radius; kept off the stars, the title and the header texts.
    readonly property var flakes: [
        [0.025, 12, 3.0], [0.13, 18, 4.0], [0.25, 9, 2.6], [0.375, 16, 3.4], [0.425, 7, 2.4],
        [0.575, 7, 2.4], [0.625, 16, 3.4], [0.75, 9, 2.6], [0.87, 18, 4.0], [0.975, 12, 3.0]
    ]
    readonly property string out: decodeURIComponent(Qt.resolvedUrl("../app/images/").toString().replace("file://", ""))
    property int saved: 0
    onSavedChanged: if (saved === 3) Qt.quit()

    function rnd(i) {   // deterministic noise in [0, 1): same bitmaps on every run
        var x = Math.sin(i * 12.9898 + 78.233) * 43758.5453;
        return x - Math.floor(x);
    }

    function goldLine(ctx, x0, x1, y, width, alpha) {
        var g = ctx.createLinearGradient(x0, 0, x1, 0);
        g.addColorStop(0, "rgba(212,175,95,0)");
        g.addColorStop(0.18, "rgba(226,192,112," + alpha + ")");
        g.addColorStop(0.5, "rgba(244,222,160," + alpha + ")");
        g.addColorStop(0.82, "rgba(226,192,112," + alpha + ")");
        g.addColorStop(1, "rgba(212,175,95,0)");
        ctx.fillStyle = g;
        ctx.fillRect(x0, y - width / 2, x1 - x0, width);
    }

    function drawGarland(ctx, phase) {
        ctx.save();
        ctx.scale(s, s);
        goldLine(ctx, 0, gw, lineY, 1.2, 0.95);   // double filet, the second one finer
        goldLine(ctx, gw * 0.04, gw * 0.96, lineY + 2.6, 0.5, 0.4);
        // Gold dust under the filet: faint, a different handful brighter in each state.
        for (var i = 0; i < 70; ++i) {
            var dx = rnd(i * 5 + 2) * gw, dy = lineY + 2 + rnd(i * 11 + 3) * 6, edge = Math.min(dx, gw - dx) / (gw * 0.18);
            var bright = (rnd(i * 13 + 7) < 0.3) === (phase === 1);
            ctx.fillStyle = "rgba(240,214,150," + (bright ? 0.55 : 0.18) * Math.min(1, edge) + ")";
            ctx.beginPath();
            ctx.arc(dx, dy, bright ? 0.7 : 0.5, 0, 2 * Math.PI);
            ctx.fill();
        }
        // Small silver snowflakes between the stars, mirrored; half of them brighter in each state.
        for (var f = 0; f < flakes.length; ++f)
            flake(ctx, flakes[f][0] * gw, flakes[f][1], flakes[f][2], f % 2 === phase ? 0.9 : 0.4, f * 0.37);
        for (var k = 0; k < stars.length; ++k) {
            var st = stars[k], x = st[0] * gw, cy = lineY + st[1] + st[2];
            ctx.strokeStyle = "rgba(222,190,115,0.85)";
            ctx.lineWidth = 0.7;
            ctx.beginPath();
            ctx.moveTo(x, lineY);
            ctx.lineTo(x, cy - st[2]);
            ctx.stroke();
            star(ctx, x, cy, st[2]);
            if (st[3] === phase)
                glint(ctx, x + st[2] * 0.75, cy - st[2] * 0.8, st[2] * 1.7);
        }
        ctx.restore();
    }

    // Six-armed snowflake: each arm with one pair of short side branches.
    function flake(ctx, x, y, r, alpha, turn) {
        ctx.save();
        ctx.translate(x, y);
        ctx.rotate(turn);
        ctx.strokeStyle = "rgba(236,242,255," + alpha + ")";
        ctx.lineWidth = r > 3 ? 0.8 : 0.65;
        ctx.lineCap = "round";
        ctx.beginPath();
        for (var i = 0; i < 6; ++i) {
            var a = i * Math.PI / 3, c = Math.cos(a), s2 = Math.sin(a), bx = c * r * 0.55, by = s2 * r * 0.55, b = r * 0.32;
            ctx.moveTo(0, 0);
            ctx.lineTo(c * r, s2 * r);
            ctx.moveTo(bx, by);
            ctx.lineTo(bx + Math.cos(a + 0.8) * b, by + Math.sin(a + 0.8) * b);
            ctx.moveTo(bx, by);
            ctx.lineTo(bx + Math.cos(a - 0.8) * b, by + Math.sin(a - 0.8) * b);
        }
        ctx.stroke();
        ctx.fillStyle = "rgba(255,255,255," + alpha + ")";
        ctx.beginPath();
        ctx.arc(0, 0, 0.6, 0, 2 * Math.PI);
        ctx.fill();
        ctx.restore();
    }

    // Faceted five-point star: each of the ten facets lit from the top left, like cut metal.
    function star(ctx, x, y, r) {
        var inner = r * 0.45, pts = [];
        for (var i = 0; i < 10; ++i) {
            var a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? inner : r;
            pts.push([x + Math.cos(a) * rr, y + Math.sin(a) * rr]);
        }
        for (i = 0; i < 10; ++i) {
            var p = pts[i], q = pts[(i + 1) % 10];
            var mid = Math.atan2((p[1] + q[1]) / 2 - y, (p[0] + q[0]) / 2 - x);
            var light = 0.5 + 0.5 * Math.cos(mid - (-Math.PI * 0.75));   // 1 facing the top left
            var c = [Math.round(150 + 105 * light), Math.round(110 + 112 * light), Math.round(45 + 120 * light)];
            ctx.fillStyle = "rgb(" + c.join(",") + ")";
            ctx.beginPath();
            ctx.moveTo(x, y);
            ctx.lineTo(p[0], p[1]);
            ctx.lineTo(q[0], q[1]);
            ctx.closePath();
            ctx.fill();
        }
    }

    // Four-point glint: thin tapered rays and a small warm core.
    function glint(ctx, x, y, r) {
        var g = ctx.createRadialGradient(x, y, 0, x, y, r * 0.6);
        g.addColorStop(0, "rgba(255,250,235,0.95)");
        g.addColorStop(1, "rgba(255,230,170,0)");
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(x, y, r * 0.6, 0, 2 * Math.PI);
        ctx.fill();
        ctx.fillStyle = "rgba(255,246,220,0.9)";
        ray(ctx, x, y, r, 0.45);
        ctx.fillStyle = "rgba(255,246,220,0.55)";
        ctx.save();
        ctx.translate(x, y);
        ctx.rotate(Math.PI / 4);
        ray(ctx, 0, 0, r * 0.55, 0.3);
        ctx.restore();
    }
    function ray(ctx, x, y, r, half) {
        ctx.beginPath();
        ctx.moveTo(x - r, y); ctx.lineTo(x, y - half); ctx.lineTo(x + r, y); ctx.lineTo(x, y + half); ctx.closePath();
        ctx.fill();
        ctx.beginPath();
        ctx.moveTo(x, y - r); ctx.lineTo(x + half, y); ctx.lineTo(x, y + r); ctx.lineTo(x - half, y); ctx.closePath();
        ctx.fill();
    }

    Repeater {
        model: 2   // glint states a, b
        Canvas {
            y: index * 50
            width: Math.ceil(w.gw * w.s)
            height: Math.ceil(w.gh * w.s)
            onPaint: w.drawGarland(getContext("2d"), index)
            onPainted: grabToImage(function (r) { r.saveToFile(w.out + "garland-" + "ab"[index] + ".png"); ++w.saved; })
        }
    }

    // Title: letters placed one by one (Canvas has no letter-spacing), then hairlines with a small diamond each side.
    readonly property string title: "JOYEUX NOËL"
    readonly property int fontPx: 36
    readonly property int track: 11         // letter spacing, px at 1.5x
    readonly property int wing: 64          // hairline length each side
    TextMetrics { id: tm; font.family: "Didot"; font.pixelSize: w.fontPx; text: w.title }
    Canvas {
        id: titleCanvas
        y: 100
        width: Math.ceil(tm.advanceWidth + w.track * (w.title.length - 1)) + 2 * (w.wing + 34)
        height: 54
        onPaint: {
            var c = getContext("2d"), x = w.wing + 34, base = 40;
            c.font = w.fontPx + "px Didot";
            var g = c.createLinearGradient(0, 12, 0, 42);
            g.addColorStop(0, "#F7EBC6");
            g.addColorStop(0.5, "#DDBA6A");
            g.addColorStop(1, "#A88132");
            c.shadowColor = "rgba(0,0,0,0.55)";
            c.shadowOffsetY = 1.5;
            c.shadowBlur = 2;
            c.fillStyle = g;
            for (var i = 0; i < w.title.length; ++i) {
                c.fillText(w.title[i], x, base);
                x += c.measureText(w.title[i]).width + w.track;
            }
            var textEnd = x - w.track, mid = base - 12;
            c.shadowColor = "rgba(0,0,0,0)";
            [[w.wing + 34 - 14, -1], [textEnd + 14, 1]].forEach(function (d) {
                c.fillStyle = "#E2C47E";                                  // diamond
                c.beginPath();
                c.moveTo(d[0], mid - 3.2); c.lineTo(d[0] + 3.2, mid); c.lineTo(d[0], mid + 3.2); c.lineTo(d[0] - 3.2, mid);
                c.closePath();
                c.fill();
                var x0 = d[1] < 0 ? d[0] - 8 - w.wing : d[0] + 8, x1 = x0 + w.wing;
                var h = c.createLinearGradient(x0, 0, x1, 0);
                h.addColorStop(d[1] < 0 ? 0 : 1, "rgba(226,196,126,0)");
                h.addColorStop(d[1] < 0 ? 1 : 0, "rgba(226,196,126,0.9)");
                c.fillStyle = h;
                c.fillRect(x0, mid - 0.6, w.wing, 1.2);
            });
        }
        onPainted: grabToImage(function (r) { r.saveToFile(w.out + "joyeux-noel.png"); ++w.saved; })
    }
}
