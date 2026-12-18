"""python3 -m unittest tools/test_fbx.py — fake Player, no Freebox needed."""
import io
import json
import socket
import sys
import tarfile
import tempfile
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).parent))
import fbx  # noqa: E402

APP = Path(__file__).resolve().parent.parent / "app"
LOG = "hello from player\nQML Image: Error transferring http://x/photo?url=a&X-Plex-Token=SECRET123&w=1 - échec\n"


def log_port(text):
    """One-shot TCP server that sends TEXT then closes, like the Player's stdout/stderr ports."""
    srv = socket.create_server(("127.0.0.1", 0))

    def serve():
        conn, _ = srv.accept()
        conn.sendall(text.encode())
        conn.close()
        srv.close()
    threading.Thread(target=serve, daemon=True).start()
    return srv.getsockname()[1]


class FakePlayer(BaseHTTPRequestHandler):
    fetched = None

    def do_POST(self):
        rpc = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/pub/devel" and rpc["method"] == "debug_qml_app", rpc
        # Like the real Player: pull the manifest from the Mac's HTTP server.
        with urllib.request.urlopen(rpc["params"]["manifest_url"]) as r:
            FakePlayer.fetched = json.load(r)
        result = {"qml_port": 1234, "stdout_port": log_port(LOG), "stderr_port": log_port("")}
        body = json.dumps({"jsonrpc": "2.0", "id": rpc["id"], "result": result}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Test(unittest.TestCase):
    def test_entry_point_picks_default(self):
        m = {"entryPoints": {"settings": {"file": "s.qml"}, "main": {"file": "main.qml", "default": True}}}
        self.assertEqual(fbx.entry_point(m), ("main", "main.qml"))
        self.assertEqual(fbx.entry_point(m, "settings"), ("settings", "s.qml"))

    def test_run_against_fake_player(self):
        player = HTTPServer(("127.0.0.1", 0), FakePlayer)
        threading.Thread(target=player.serve_forever, daemon=True).start()
        fbx.PLAYER_PORT = player.server_address[1]
        out = io.StringIO()
        real_stdout, sys.stdout = sys.stdout, out
        try:
            fbx.cmd_run(SimpleNamespace(app=str(APP), host="127.0.0.1", entry=None, wait=False, url=None))
        finally:
            sys.stdout = real_stdout
            player.shutdown()
            player.server_close()
        self.assertEqual(FakePlayer.fetched["identifier"], json.loads((APP / "manifest.json").read_text())["identifier"])
        self.assertEqual(out.getvalue(), LOG.replace("SECRET123", "…"))

    def test_desktop_overlay(self):
        with tempfile.TemporaryDirectory() as d:
            fbx.make_desktop_overlay(Path(d))
            qml = (Path(d) / "fbx/application/application.qml").read_text()
            self.assertIn("Qt.quit()", qml)
            self.assertIn("width: 1227", qml)
            self.assertIn("uiHeight: 685", qml)
            self.assertNotIn("Window.FullScreen", qml)
            self.assertTrue((Path(d) / "fbx/application/qmldir").exists())

    def test_package(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / "pkg.tar.gz"
            fbx.cmd_package(SimpleNamespace(app=str(APP), out=str(out)))
            with tarfile.open(out) as t:
                names = t.getnames()
                self.assertIn("main.qml", names)
                self.assertIn("manifest.json", names)
                self.assertFalse([n for n in names if n.startswith(".") or "/." in n])


if __name__ == "__main__":
    unittest.main()
