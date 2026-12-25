# A server for the one setec call that reads a secret, and for that one secret.
# The real servers need a tailnet, even in dev mode. `keys` are its versions,
# from 1 up; /run/setec-active picks the active one. /run/setec-mode makes it
# misbehave: deny, wrong or hang.
{
  pkgs,
  name,
  keys,
  port ? 80,
}:
pkgs.writers.writePython3 "setec-stand-in" { flakeIgnore = [ "E501" ]; } ''
  import base64
  import http.server
  import json
  import pathlib
  import time


  KEYS = json.loads('${builtins.toJSON keys}')


  def read(path, default):
      path = pathlib.Path(path)
      return path.read_text().strip() if path.exists() else default


  class Handler(http.server.BaseHTTPRequestHandler):
      def do_POST(self):
          mode = read("/run/setec-mode", "")
          request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
          if self.path != "/api/get" or request["Name"] != "${name}":
              return self.send_error(404, "not found")
          # 0 is the active version, as in setec.
          version = request.get("Version") or int(read("/run/setec-active", "1"))
          if mode == "deny":
              return self.send_error(403, "access denied")
          if mode == "hang":
              time.sleep(3600)
          value = "0" * 64 if mode == "wrong" else KEYS[version - 1]
          body = json.dumps({"Value": base64.b64encode(value.encode()).decode(), "Version": version}).encode()
          self.send_response(200)
          self.send_header("Content-Type", "application/json")
          self.send_header("Content-Length", str(len(body)))
          self.end_headers()
          self.wfile.write(body)


  http.server.ThreadingHTTPServer(("", ${toString port}), Handler).serve_forever()
''
