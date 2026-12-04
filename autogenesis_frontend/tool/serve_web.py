#!/usr/bin/env python
"""Serve a web build locally the way the edge serves it – for walks and dev.

    python tool/serve_web.py <port> <build dir>

Production's nginx answers every page address with the app's index.html
(nginx-common.inc): an event is `/<handle>/<event>` or `/e/<token>`, and the
app reads which one from the address. `python -m http.server` answers those
with 404, so local walks had to use the old `/#/e/<token>` hash links – the
one form real guests no longer get, and the one with its own bugs (walk, Sep
22: a refresh or a back lost the event). This serves real files as they are
and every other address as index.html, so a local link is a real link.

It does not stitch in the event's head (the edge's SSI subrequest); the app
fetches what it needs itself, exactly as it does when the edge's head fails.
Local only: no caching, bound to 127.0.0.1.
"""

import http.server
import os
import sys
from functools import partial


class SpaHandler(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        path = self.translate_path(self.path)
        last = self.path.split("?", 1)[0].rstrip("/").rsplit("/", 1)[-1]
        if not os.path.exists(path) and "." not in last:
            # An address, not a file: the app answers it. A missing FILE
            # (anything with an extension) stays a 404, so a broken asset
            # shows as one instead of as a page of HTML.
            self.path = "/index.html"
        return super().send_head()

    def end_headers(self):
        # A rebuild must show on the next reload, not after a cache expires.
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    port, root = int(sys.argv[1]), sys.argv[2]
    handler = partial(SpaHandler, directory=root)
    with http.server.ThreadingHTTPServer(("127.0.0.1", port), handler) as httpd:
        print(f"Serving {root} on http://localhost:{port} (every address is the app)")
        httpd.serve_forever()


if __name__ == "__main__":
    main()
