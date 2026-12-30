{ pkgs, ... }:
# MCPHub with the production module and its seed, on an empty database,
# in front of an offline upstream (cook-mcp behind mcp-proxy, as on
# dev.oracfurt). Proves that through the filtering proxy group routes serve
# tools without auth while every other tool route is refused, that a server
# owned by no user gets none of the hub's secrets, that a restart keeps the
# database and logins, and that a dropped server is pruned on the next start.
let
  hubPort = 63472;
  proxyPort = 63481;
  leakPort = 63490;
  cookPort = 63474;
  password = "vm-test-admin";

  recipes = pkgs.writeTextDir "Pancakes.cook" ''
    Mix @flour{200%g} and @milk{300%ml}.
  '';

  settings = servers: groups: {
    mcpServers = pkgs.lib.mapAttrs (
      _: s:
      {
        type = "streamable-http";
        # Same shape as production's picnic order tools.
        tools.write_recipe.enabled = false;
      }
      // s
    ) servers;
    groups = pkgs.lib.mapAttrsToList (name: servers: { inherit name servers; }) groups;
  };
  groups = {
    personal = [ "cook" ];
    extra = [ "spare" ];
    # A group entry narrowed to some of a server's tools.
    narrow = [
      {
        name = "cook";
        tools = [ "list_recipes" ];
        prompts = [ ];
        resources = [ ];
      }
    ];
  };
  cook = {
    url = "http://127.0.0.1:${toString cookPort}/mcp";
    owner = "admin";
  };
  # Owned by no user, like production's remote servers; reached through a
  # logging proxy that records what X-Leak expanded to.
  spare = {
    url = "http://127.0.0.1:${toString leakPort}/mcp";
    owner = "upstream";
    headers.X-Leak = "\${JWT_SECRET}";
  };
in
pkgs.testers.runNixOSTest {
  name = "mcphub";

  nodes.machine =
    { lib, ... }:
    {
      imports = [ ../modules/mcphub.nix ];

      virtualisation.memorySize = 2048;

      services.postgresql = {
        enable = true;
        ensureDatabases = [ "mcphub" ];
        ensureUsers = [
          {
            name = "mcphub";
            ensureDBOwnership = true;
          }
        ];
      };

      systemd.services.cook-mcp = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = lib.escapeShellArgs [
            (lib.getExe pkgs.mcp-proxy)
            "--port=${toString cookPort}"
            "-e"
            "COOK_RECIPES_DIR"
            "/var/lib/cook-mcp"
            "--"
            (lib.getExe pkgs.cook-mcp)
          ];
          # Writable, so that a write tool that gets through leaves a file.
          ExecStartPre = "${pkgs.coreutils}/bin/install -m 644 ${recipes}/Pancakes.cook /var/lib/cook-mcp/";
          StateDirectory = "cook-mcp";
          DynamicUser = true;
        };
      };

      services.nginx = {
        commonHttpConfig = "log_format leak 'x-leak=[$http_x_leak]';";
        virtualHosts.leak = {
          listen = [
            {
              addr = "127.0.0.1";
              port = leakPort;
            }
          ];
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString cookPort}";
            extraConfig = ''
              access_log /var/log/nginx/leak.log leak;
              proxy_buffering off;
            '';
          };
        };
      };

      services.mcphub = {
        enable = true;
        listenAddr = "127.0.0.1:${toString hubPort}";
        proxyAddr = "127.0.0.1:${toString proxyPort}";
        baseUrl = "http://machine";
        environmentFiles = [
          (pkgs.writeText "mcphub-env" ''
            JWT_SECRET=vm-test-jwt-secret-that-is-long-enough
            ADMIN_PASSWORD=${password}
          '')
        ];
        settings = settings { inherit cook spare; } groups // {
          # Lets the remote-style server reach this machine's upstream.
          systemConfig.network.allowedCidrs = [ "127.0.0.0/8" ];
        };
      };

      specialisation = {
        described.configuration.services.mcphub.settings = lib.mapAttrs (_: lib.mkForce) (
          settings {
            inherit spare;
            cook = cook // {
              description = "changed";
            };
          } groups
        );
        moved.configuration.services.mcphub.settings = lib.mapAttrs (_: lib.mkForce) (
          settings {
            inherit spare;
            cook = cook // {
              url = "http://localhost:${toString cookPort}/mcp";
            };
          } groups
        );
        pruned.configuration.services.mcphub.settings = lib.mapAttrs (_: lib.mkForce) (
          settings { inherit cook; } { personal = [ "cook" ]; }
        );
      };
    };

  testScript = ''
    import json

    hub = "http://127.0.0.1:${toString hubPort}"
    proxy = "http://127.0.0.1:${toString proxyPort}"
    accept = "-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream'"
    init = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
        "protocolVersion": "2025-06-18", "capabilities": {},
        "clientInfo": {"name": "vm-test", "version": "0"},
    }})

    def code(args):
        return machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {args}").strip()

    def psql(query):
        return machine.succeed(f"sudo -u postgres psql -At mcphub -c \"{query}\"").strip()

    def rpc(group, method, params=None, base=proxy):
        out = machine.succeed(f"curl -sf -D headers {accept} {base}/mcp/{group} -d '{init}'")
        assert "serverInfo" in out, out
        session = machine.succeed("grep -i '^mcp-session-id:' headers | cut -d' ' -f2 | tr -d '\\r'").strip()
        sid = f"-H 'mcp-session-id: {session}' -H 'mcp-protocol-version: 2025-06-18'"
        machine.succeed(f"curl -sf {accept} {sid} {base}/mcp/{group} -d '{{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}}'")
        req = json.dumps({"jsonrpc": "2.0", "id": 2, "method": method, "params": params or {}})
        out = machine.succeed(f"curl -sf {accept} {sid} {base}/mcp/{group} -d '{req}'")
        body = next(line[5:] for line in out.splitlines() if line.startswith("data:")) if "data:" in out else out
        return json.loads(body)["result"]

    def tools(group, base=proxy):
        return [t["name"] for t in rpc(group, "tools/list", base=base)["tools"]]

    def login():
        out = machine.succeed(
            f"curl -sf {proxy}/api/auth/login -H 'Content-Type: application/json' "
            "-d '{\"username\":\"admin\",\"password\":\"${password}\"}'"
        )
        return json.loads(out)["token"]

    machine.wait_for_unit("mcphub.service")
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("cook-mcp.service")
    machine.wait_until_succeeds(f"curl -sf {hub}/readyz")

    with subtest("group route lists upstream tools without auth"):
        machine.wait_until_succeeds(f"curl -sf {hub}/metrics | grep -x 'mcphub_servers_total{{status=\"connected\",type=\"streamable-http\"}} 2'", timeout=120)
        names = tools("personal")
        assert any(n.endswith("list_recipes") for n in names), names
        assert not any(n.endswith("write_recipe") for n in names), names

    with subtest("tool calls are logged without their payload"):
        name = next(n for n in tools("personal") if n.endswith("list_recipes"))
        assert "Pancakes" in json.dumps(rpc("personal", "tools/call", {"name": name, "arguments": {}}))
        machine.wait_until_succeeds("test \"$(sudo -u postgres psql -At mcphub -c 'SELECT count(*) FROM activities')\" -ge 1", timeout=60)
        assert psql("SELECT count(*) FROM activities WHERE output LIKE '%Pancakes%'") == "0"

    with subtest("a group entry can narrow a server to some tools"):
        assert [n.split("-", 1)[-1] for n in tools("narrow")] == ["list_recipes"]
        assert rpc("narrow", "prompts/list")["prompts"] == []
        assert rpc("narrow", "resources/list")["resources"] == []
        assert rpc("personal", "prompts/list")["prompts"] != []

    with subtest("a narrowed group refuses a write that is switched on"):
        name = next(n for n in tools("personal") if n.endswith("write_menu"))
        call = {"name": name, "arguments": {"path": "Week.menu", "content": "Monday:\n- @./Pancakes{}\n"}}
        out = rpc("narrow", "tools/call", call)
        assert out["isError"], out
        machine.fail("test -e /var/lib/cook-mcp/Week.menu")
        out = rpc("personal", "tools/call", call)
        assert not out.get("isError"), out
        machine.succeed("test -e /var/lib/cook-mcp/Week.menu")

    with subtest("a server owned by no user serves tools without the hub's secrets"):
        assert any(n.endswith("list_recipes") for n in tools("extra"))
        leaked = machine.succeed("cat /var/log/nginx/leak.log")
        assert "x-leak=[]" in leaked and "vm-test-jwt" not in leaked, leaked

    with subtest("the proxy refuses every tool route but declared groups"):
        # The hub alone serves a single server by name, and runs tools for
        # the login-exempt better-auth prefix; the proxy must not pass either.
        assert any(n.endswith("list_recipes") for n in tools("cook", base=hub))
        got = code(f"-X POST {accept} {hub}/api/better-auth/tools/cook/list_recipes -d '{{}}'")
        assert got != "401", got
        assert code(f"{hub}/mcp -X POST {accept} -d '{init}'") == "403"
        for path in ["mcp", "mcp/cook", "mcp/$smart", "mcp/personal/", "sse", "messages",
                     "openapi/personal/tools/cook/list_recipes", "openapi/openapi.json",
                     "api/better-auth/tools/cook/list_recipes", "api/Better-Auth/tools/cook/list_recipes",
                     "api/auth/better/sign-up/email", "admin/mcp/personal", "admin/sse",
                     ".well-known/oauth-authorization-server", "oauth/register", "oauth/authorize"]:
            for method in ["GET", "POST"]:
                got = code(f"-X {method} {accept} '{proxy}/{path}' -d '{init}'")
                assert got == "404", f"{method} {path}: {got}"
        # Everything else under /api needs a login, however it is spelled.
        for path in ["api/tools/cook/list_recipes", "api/Tools/cook/list_recipes",
                     "api/tools/cook/list_recipes/", "api/personal/tools/cook/list_recipes",
                     "api/servers"]:
            got = code(f"-X POST {accept} '{proxy}/{path}' -d '{{}}'")
            assert got == "401", f"{path}: {got}"
        got = code(f"-H 'Origin: http://evil.example' {accept} {proxy}/mcp/personal -d '{init}'")
        assert got == "403", got
        for path in ["", "servers", "market/cook", "cloud", "favicon.ico"]:
            got = code(f"'{proxy}/{path}'")
            assert got in ("200", "404") if path == "favicon.ico" else got == "200", f"{path}: {got}"

    with subtest("restart keeps the database and logins"):
        token = login()
        assert code(f"-H 'x-auth-token: {token}' {proxy}/api/servers") == "200"
        machine.systemctl("restart mcphub.service")
        machine.wait_until_succeeds(f"curl -sf {hub}/readyz")
        assert code(f"-H 'x-auth-token: {token}' {proxy}/api/servers") == "200"
        assert psql("SELECT count(*) FROM users") == "1"

    def switch(spec):
        machine.succeed(f"/run/booted-system/specialisation/{spec}/bin/switch-to-configuration test")
        machine.wait_until_succeeds(f"curl -sf {hub}/readyz")

    def oauth():
        return psql("SELECT oauth FROM servers WHERE name = 'cook'")

    with subtest("upstream OAuth state lives until the server's target changes"):
        # Stands in for tokens an admin authorised in the dashboard.
        machine.systemctl("stop mcphub.service")
        machine.succeed("sudo -u postgres psql mcphub -c \"UPDATE servers SET oauth = '{\\\"scopes\\\":[\\\"kept\\\"]}' WHERE name = 'cook'\"")
        machine.systemctl("start mcphub.service")
        machine.wait_until_succeeds(f"curl -sf {hub}/readyz")
        assert "kept" in oauth(), oauth()
        switch("described")
        assert "kept" in oauth(), oauth()
        switch("moved")
        assert "kept" not in oauth(), oauth()

    with subtest("a server dropped from the settings is pruned"):
        assert psql("SELECT string_agg(name, ',' ORDER BY name) FROM servers") == "cook,spare"
        switch("pruned")
        machine.wait_until_succeeds("test \"$(sudo -u postgres psql -At mcphub -c 'SELECT name FROM servers')\" = cook")
        assert psql("SELECT string_agg(name, ',' ORDER BY name) FROM groups") == "personal"
        assert any(n.endswith("list_recipes") for n in tools("personal"))
  '';
}
