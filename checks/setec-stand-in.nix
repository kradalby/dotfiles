# A server for the one setec call that reads a secret, with every secret the
# same. The real servers need a tailnet, even in dev mode. /run/setec-mode makes
# it misbehave: deny, wrong or hang.
{
  pkgs,
  key,
  port ? 80,
}:
pkgs.writers.writePython3 "setec-stand-in" { flakeIgnore = [ "E501" ]; } ''
  import base64
  import http.server
  import json
  import pathlib
  import time


  class Handler(http.server.BaseHTTPRequestHandler):
      def do_POST(self):
          mode = pathlib.Path("/run/setec-mode")
          mode = mode.read_text().strip() if mode.exists() else ""
          self.rfile.read(int(self.headers["Content-Length"]))
          if mode == "deny":
              return self.send_error(403, "access denied")
          if mode == "hang":
              time.sleep(3600)
          value = "0" * 64 if mode == "wrong" else "${key}"
          body = json.dumps({"Value": base64.b64encode(value.encode()).decode(), "Version": 1}).encode()
          self.send_response(200)
          self.send_header("Content-Type", "application/json")
          self.send_header("Content-Length", str(len(body)))
          self.end_headers()
          self.wfile.write(body)


  http.server.ThreadingHTTPServer(("", ${toString port}), Handler).serve_forever()
''
