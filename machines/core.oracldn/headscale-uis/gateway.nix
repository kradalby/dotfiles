{
  pkgs,
  consoles,
  runtime,
  upstream,
  healthPort,
}:
let
  inherit (pkgs) lib;
  backend = console: "http://127.0.0.1:${toString console.port}";
  vhost = name: console: ''
    server {
      listen unix:${runtime}/ingress/${name}.sock;
      server_name ${console.host};
      if ($http_host != $server_name) { return 421; }
      if ($ui_origin_denied) { return 403; }
      if ($ui_site_denied) { return 403; }
      ${lib.optionalString (console.entry != "/") "location = / { return 302 ${console.entry}; }"}
      ${
        if console ? root then
          ''
            root ${console.root};
            location ^~ /api/v1/ {
              proxy_set_header Cookie "";
              proxy_pass ${upstream};
            }
            location = /health { proxy_pass ${upstream}; }
            location = /version { proxy_pass ${upstream}; }
            location ^~ /api/ { return 404; }
            location = /ts2021 { return 404; }
            location ${console.entry} { try_files $uri $uri.html $uri/ ${console.entry}index.html; }
            ${lib.optionalString (console.entry != "/") "location / { return 404; }"}
          ''
        else
          ''
            location / {
              proxy_http_version 1.1;
              proxy_buffering off;
              proxy_set_header Host $server_name;
              proxy_set_header X-Forwarded-Host $server_name;
              proxy_set_header X-Forwarded-Proto https;
              proxy_set_header X-Forwarded-Port 443;
              proxy_set_header X-Forwarded-For "";
              proxy_set_header X-Real-IP "";
              proxy_set_header Forwarded "";
              ${lib.optionalString (name == "headplane") ''
                proxy_set_header Remote-User owner;
                proxy_set_header Remote-Email "";
                proxy_set_header Remote-Name Owner;
                proxy_set_header Remote-Picture "";
              ''}
              proxy_set_header Upgrade $http_upgrade;
              proxy_set_header Connection $ui_connection;
              proxy_pass ${backend console};
            }
          ''
      }
    }
  '';
  health = lib.mapAttrsToList (
    name: console:
    if console ? root then
      "location = /${name} { alias ${console.root}${console.entry}index.html; }"
    else
      ''
        location = /${name} {
          auth_request /_health/${name};
          empty_gif;
        }
        location = /_health/${name} {
          internal;
          proxy_pass_request_body off;
          proxy_pass_request_headers off;
          proxy_set_header Content-Length "";
          proxy_set_header Host ${console.host};
          proxy_pass ${backend console}${console.health};
        }
      ''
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
    # Allow links to the consoles while rejecting cross-site requests to their actions.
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
      listen 127.0.0.1:${toString healthPort};
      location = /headscale-api { proxy_pass ${upstream}/health; }
      ${lib.concatStringsSep "\n" health}
      location / { return 404; }
    }
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList vhost consoles)}
  }
''
