{
  pkgs,
  consoles,
  runtime,
  keyDir ? runtime,
  upstream,
  healthPort,
}:
let
  inherit (pkgs) lib;
  api = ''
    location ^~ /api/v1/ {
      proxy_pass http://${upstream}/api/v1/;
    }
    location = /health { proxy_pass http://${upstream}/health; }
    location = /version { proxy_pass http://${upstream}/version; }
  '';
  upstreamHeaders = ''
    include ${keyDir}/authorization.conf;
    proxy_set_header Host ${upstream};
    proxy_set_header Cookie "";
    proxy_set_header Connection "";
    proxy_hide_header Access-Control-Allow-Origin;
    proxy_hide_header Set-Cookie;
  '';
  backend = console: "http://unix:${console.socket}";
  vhost = name: console: ''
    server {
      listen unix:${runtime}/ingress/${name}.sock;
      server_name ${console.host};
      if ($http_host != $server_name) { return 421; }
      if ($ui_origin_denied) { return 403; }
      if ($ui_site_denied) { return 403; }
      add_header Cache-Control no-store always;
      add_header Content-Security-Policy "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'" always;
      add_header X-Content-Type-Options nosniff always;
      location = /ts2021 { return 404; }
      location ^~ /api/headscale/ { return 404; }
      ${lib.optionalString (console.entry != "/") "location = / { return 302 ${console.entry}; }"}
      ${(console.extraLocations or (_: "")) (console.socket or null)}
      ${
        if console ? root then
          ''
            ${upstreamHeaders}
            ${api}
            root ${console.root};
            location ^~ /api/ { return 404; }
            location ${console.entry} { try_files $uri $uri.html $uri/ ${console.entry}index.html; }
            ${lib.optionalString (console.entry != "/") "location / { return 404; }"}
          ''
        else
          ''
            proxy_http_version 1.1;
            proxy_buffering off;
            proxy_set_header Host $server_name;
            proxy_set_header X-Forwarded-Host $server_name;
            proxy_set_header X-Forwarded-Proto https;
            proxy_set_header X-Forwarded-Port 443;
            proxy_set_header X-Forwarded-For "";
            proxy_set_header X-Real-IP "";
            proxy_set_header Forwarded "";
            proxy_set_header Remote-User "kradalby";
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $ui_connection;
            location ^~ /api/v1/ { return 404; }
            location ${console.entry} { proxy_pass ${backend console}; }
            ${lib.optionalString (console.entry != "/") "location / { return 404; }"}
          ''
      }
    }
  '';
  health = lib.mapAttrsToList (
    name: console:
    if console ? root then
      "location = /${name} { alias ${console.root}${console.entry}index.html; }"
    else
      "location = /${name} { proxy_pass ${backend console}:${console.health}; proxy_set_header Host ${console.host}; }"
  ) consoles;
in
pkgs.writeText "headscale-uis-nginx.conf" ''
  daemon off;
  master_process off;
  error_log stderr warn;
  pid ${runtime}/nginx.pid;
  events {}
  http {
    include ${pkgs.nginx}/conf/mime.types;
    default_type application/octet-stream;
    access_log off;
    absolute_redirect off;
    client_body_temp_path ${runtime}/client-body;
    proxy_temp_path ${runtime}/proxy;
    fastcgi_temp_path ${runtime}/fastcgi;
    uwsgi_temp_path ${runtime}/uwsgi;
    scgi_temp_path ${runtime}/scgi;
    map $http_upgrade $ui_connection { default upgrade; "" close; }
    # A link from another site may open a console in its own tab.
    map "$http_sec_fetch_site|$request_method|$http_sec_fetch_mode|$http_sec_fetch_dest" $ui_site_denied {
      default 0;
      ~^(same-site|cross-site)\|GET\|navigate\|document$ 0;
      ~^(same-site|cross-site)\| 1;
    }
    map "$request_method|$http_origin|$server_name" $ui_origin_denied {
      default 1;
      ~^(GET|HEAD)\|\| 0;
      ~^[A-Z]+\|https://([a-z0-9.-]+)\|\1$ 0;
    }
    server {
      listen unix:${runtime}/api.sock;
      server_name localhost;
      ${upstreamHeaders}
      ${api}
      location / { return 404; }
    }
    server {
      listen 127.0.0.1:${toString healthPort};
      location = /headscale-api {
        ${upstreamHeaders}
        proxy_pass http://${upstream}/api/v1/health;
      }
      ${lib.concatStringsSep "\n" health}
      location / { return 404; }
    }
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList vhost consoles)}
  }
''
