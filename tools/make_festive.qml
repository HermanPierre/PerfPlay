import QtQuick 2.7
import QtQuick.Window 2.2

// Draws the Christmas bitmaps into app/images/ (offline; run again only to change them):
//   /opt/homebrew/opt/qt@5/bin/qmlscene tools/make_festive.qml
// garland-a.png / garland-b.png: warm-white fairy lights on a bronze wire, two twinkle states that Festive.qml swaps.
// joyeux-noel.png: gold script title for HomePage (Snell Roundhand, a macOS font, so it is baked here, not live text).
// Everything is drawn at 1.5x and shown at 1/1.5 in QML: 1:1 on a 1080p screen (UiScaler 720 -> 1080).
// The garland stays 1841 px wide, under the 2048 px texture limit of old GPUs.
Window {
    id: w
    width: 1900
    height: 200
    visible: true
    color: "#00000000"

    readonly property real s: 1.5
    readonly property int gw: 1227     // logical garland width = app window width
    readonly property int gh: 28       // logical garland height (bulbs + glow)
    readonly property int swags: 8
    readonly property int perSwag: 6
    readonly property string out: Qt.resolvedUrl("../app/images/").toString().replace("file://", "")
    property int saved: 0
    onSavedChanged: if (saved === 3) Qt.quit()

    function rnd(i) {   // deterministic noise in [0, 1): same bitmaps on every run
        var x = Math.sin(i * 12.9898 + 78.233) * 43758.5453;
        return x - Math.floor(x);
    }

    // Wire: one parabola per swag, hooks at the top edge, 10 px sag.
    function wireY(x, sw) {
        var t = (x - (Math.floor(x / sw) + 0.5) * sw) / (sw / 2);
        return 1.5 + 10 * (1 - t * t);
    }

    function drawGarland(ctx, phase) {
        var sw = gw / swags, x;
        ctx.save();
        ctx.scale(s, s);
        ctx.strokeStyle = "#7A5C36";
        ctx.lineWidth = 1.1;
        ctx.beginPath();
        for (x = 0; x <= gw; ++x)
            ctx.lineTo(x, wireY(Math.min(x, gw - 0.01), sw));
        ctx.stroke();
        for (var i = 0; i < swags * perSwag; ++i) {
            x = (Math.floor(i / perSwag) + (i % perSwag + 0.5) / perSwag) * sw;
            var a = rnd(i * 3 + 1), b = rnd(i * 7 + 5);
            var lvA = a < 0.33 ? 0 : a < 0.75 ? 1 : 2;                   // 0 bright, 1 lit, 2 dim
            var lvB = b < 0.45 && lvA !== 1 ? 2 - lvA : lvA;             // ~1 bulb in 3 swaps bright <-> dim
            var slope = (wireY(Math.min(x + 1, gw - 0.01), sw) - wireY(Math.max(x - 1, 0), sw)) / 2;
            bulb(ctx, x, wireY(x, sw), Math.atan(slope) * 0.6, phase ? lvB : lvA);
        }
        ctx.restore();
    }

    // One bulb hanging under the wire at (x, y), tilted a little with the wire.
    function bulb(ctx, x, y, angle, lv) {
        var ga = [0.45, 0.24, 0.08][lv], gr = [11, 9, 6][lv];
        ctx.save();
        ctx.translate(x, y);
        ctx.rotate(angle);
        var g = ctx.createRadialGradient(0, 6.4, 0, 0, 6.4, gr);
        g.addColorStop(0, "rgba(255,196,110," + ga + ")");
        g.addColorStop(0.45, "rgba(255,170,70," + ga * 0.45 + ")");
        g.addColorStop(1, "rgba(255,160,60,0)");
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(0, 6.4, gr, 0, 2 * Math.PI);
        ctx.fill();
        ctx.fillStyle = "#4A3920";                                    // socket
        ctx.fillRect(-1.4, -0.5, 2.8, 3.2);
        var glass = ctx.createRadialGradient(-0.7, 5.5, 0.2, 0, 6.4, 3.8);
        glass.addColorStop(0, ["#FFF7E6", "#FFE0A6", "#B88A52"][lv]);
        glass.addColorStop(1, ["#FFC66E", "#E8A855", "#7A5A36"][lv]);
        ctx.fillStyle = glass;
        ctx.beginPath();
        ctx.ellipse(-2.7, 2.8, 5.4, 7.2);
        ctx.fill();
        ctx.restore();
    }

    Repeater {
        model: 2   // twinkle states a, b
        Canvas {
            y: index * 50
            width: Math.ceil(w.gw * w.s)
            height: Math.ceil(w.gh * w.s)
            onPaint: w.drawGarland(getContext("2d"), index)
            onPainted: grabToImage(function (r) { r.saveToFile(w.out + "garland-" + "ab"[index] + ".png"); ++w.saved; })
        }
    }

    TextMetrics {
        id: tm
        font.family: "Snell Roundhand"
        font.bold: true
        font.pixelSize: 54
        text: "Joyeux Noël"
    }
    Canvas {
        y: 100
        width: Math.ceil(tm.advanceWidth) + 40
        height: 76
        onPaint: {
            var c = getContext("2d"), g = c.createLinearGradient(0, 14, 0, 62);
            g.addColorStop(0, "#F7E7B4");
            g.addColorStop(0.55, "#E0B661");
            g.addColorStop(1, "#B88A3A");
            c.font = "bold 54px 'Snell Roundhand'";
            c.shadowColor = "rgba(255,190,90,0.35)";
            c.shadowBlur = 10;
            c.fillStyle = g;
            c.fillText(tm.text, 20, 52);
        }
        onPainted: grabToImage(function (r) { r.saveToFile(w.out + "joyeux-noel.png"); ++w.saved; })
    }
}
