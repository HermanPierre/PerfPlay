"""python3 -m unittest tools/test_profile_access.py — a restricted Plex Home profile never sees another library."""
import json
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlencode

sys.path.insert(0, str(Path(__file__).parent))
import fakeplex  # noqa: E402


class ProfileAccess(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), fakeplex.Handler)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.srv.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.srv.server_close()

    def call(self, path, token, method="GET", /, **query):  # positional-only: "path" is also a query key
        """(status, parsed JSON or None), token in the header like Plex.js."""
        url = self.base + path + ("?" + urlencode(query) if query else "")
        req = urllib.request.Request(url, method=method, headers={"X-Plex-Token": token, "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req) as r:
                body = r.read()
                return r.status, json.loads(body) if "json" in r.headers.get("Content-Type", "") else None
        except urllib.error.HTTPError as e:
            e.close()
            return e.code, None

    def switch(self, title, pin=None):
        """The client sequence: home users, switch (new user token), resources (that profile's server token)."""
        code, home = self.call("/api/v2/home/users", fakeplex.USER_TOKEN)
        self.assertEqual(code, 200)
        uuid = next(u["uuid"] for u in home["users"] if u["title"] == title)
        code, user = self.call(f"/api/v2/home/users/{uuid}/switch", fakeplex.USER_TOKEN, "POST",
                               **({"pin": pin} if pin else {}))
        self.assertEqual(code, 201)
        code, res = self.call("/api/v2/resources", user["authToken"])
        self.assertEqual(code, 200)
        return user["authToken"], next(r["accessToken"] for r in res if "server" in r["provides"])

    def sections(self, token):
        code, c = self.call("/library/sections", token)
        self.assertEqual(code, 200)
        return {d["key"] for d in c["MediaContainer"]["Directory"]}

    def keys(self, c):
        return [m["ratingKey"] for h in c["MediaContainer"].get("Hub", [c["MediaContainer"]])
                for m in h.get("Metadata", [])]

    def test_restricted_profile_sees_only_its_library(self):
        user_token, token = self.switch("Enfants")
        self.assertNotIn(token, (fakeplex.SERVER_TOKEN, user_token))
        movies = set(fakeplex.SECTIONS["1"])
        for t in (token, user_token):  # the PMS restricts both of the profile's tokens
            self.assertEqual(self.sections(t), {"1"})
            code, c = self.call("/library/sections/1/all", t)
            self.assertEqual(code, 200)
            self.assertTrue(set(self.keys(c)) and set(self.keys(c)) <= movies)
            code, c = self.call("/hubs/continueWatching", t)  # 2203 (an episode) is in progress too
            self.assertEqual(code, 200)
            self.assertEqual(self.keys(c), ["1004"])
            code, c = self.call("/hubs/search", t, query="e", limit=1000)
            self.assertEqual(code, 200)
            self.assertTrue(self.keys(c) and set(self.keys(c)) <= movies)
            self.assertEqual(self.call("/library/metadata/1001", t)[0], 200)
            forbidden = [("GET", "/library/sections/2/all", {}), ("GET", "/library/sections/3/all", {}),
                         ("GET", "/library/sections/2/genre", {}), ("GET", "/library/sections/2/decade", {}),
                         ("GET", "/library/metadata/2001", {}), ("GET", "/library/metadata/2203", {}),
                         ("GET", "/library/metadata/2001/children", {}), ("GET", "/library/metadata/2101/children", {}),
                         ("GET", "/photo/:/transcode", {"url": "/library/metadata/2001/thumb/1700000000"}),
                         ("GET", "/video/:/transcode/universal/decision", {"path": "/library/metadata/2203"}),
                         ("GET", "/video/:/transcode/universal/start.m3u8", {"path": "/library/metadata/2203"}),
                         ("GET", "/library/parts/2203/1700000000/file.mp4", {}),
                         ("PUT", "/library/parts/2203", {"audioStreamID": "22031"}),
                         ("GET", "/:/scrobble", {"key": "2203", "identifier": "com.plexapp.plugins.library"}),
                         ("GET", "/:/timeline", {"ratingKey": "2203", "key": "/library/metadata/2203", "time": "1"}),
                         ("PUT", "/actions/removeFromContinueWatching", {"ratingKey": "2203"}),
                         ("PUT", "/library/metadata/2001/refresh", {})]
            for method, path, query in forbidden:
                self.assertEqual(self.call(path, t, method, **query)[0], 401, (path, query))
        # Its server token must not open plex.tv (no way to fetch another profile's tokens).
        self.assertEqual(self.call("/api/v2/resources", token)[0], 401)
        self.assertEqual(self.call("/api/v2/home/users", token)[0], 401)

    def test_other_profiles_see_everything(self):
        self.assertEqual(self.switch("Principal")[1], fakeplex.SERVER_TOKEN)
        self.assertEqual(self.call("/api/v2/home/users/fakeado/switch", fakeplex.USER_TOKEN, "POST")[0], 403)
        _, ado = self.switch("Ado", "1234")
        self.assertNotIn(ado, (fakeplex.SERVER_TOKEN, self.switch("Enfants")[1]))
        for t in (fakeplex.SERVER_TOKEN, ado):
            self.assertEqual(self.sections(t), {"1", "2", "3"})
            self.assertEqual(self.call("/library/sections/2/all", t)[0], 200)
            self.assertEqual(self.call("/library/metadata/2203", t)[0], 200)
            code, c = self.call("/hubs/continueWatching", t)
            self.assertIn("2203", self.keys(c))
        self.assertEqual(self.call("/library/sections", fakeplex.USER_TOKEN)[0], 401)  # account token: plex.tv only


if __name__ == "__main__":
    unittest.main()
