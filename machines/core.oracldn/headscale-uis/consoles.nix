{
  headscale-ui = {
    entry = "/web/";
    static = true;
  };
  headscale-admin = {
    entry = "/admin/";
    static = true;
  };
  headscale-piying = {
    entry = "/dashboard/";
    static = true;
  };
  headscale-munmun = {
    entry = "/";
    static = true;
  };
  headscale-web = {
    entry = "/";
    static = true;
  };
  headscale-webui = {
    entry = "/";
    static = true;
  };
  headscale-yoofi = {
    entry = "/";
    static = true;
    extraLocations = _: ''
      location = /admin/settings { return 404; }
      location = /api/backend/md-checker {
        if ($request_method != GET) { return 405; }
        default_type application/json;
        return 200 '{"status":200,"data":{"username":"kradalby","is_login":true,"have_apikey":true}}';
      }
    '';
  };
  panescale = {
    entry = "/";
    health = "/users";
  };
  headplane = {
    entry = "/admin/";
    health = "/admin/healthz";
    extraLocations = _: ''
      location ^~ /admin/ssh/ { return 404; }
    '';
  };
  headcontrol = {
    entry = "/";
    health = "/healthz";
    extraLocations = _: ''
      location ~ ^/(setup|settings|api/(test-connection|save-settings|update-settings))/?$ { return 404; }
    '';
  };
  headscale-panel = {
    entry = "/panel/";
    health = "/panel/api/v1/readyz";
    extraLocations = socket: ''
      location ~ ^/panel/api/v1/(setup/(preflight|connectivity-check|init)|auth/(register|panel-sso/.*)|idp/.*|system/config/connection/test)/?$ { return 404; }
      location = /panel/api/v1/system/config/connection {
        if ($request_method !~ ^(GET|HEAD)$) { return 403; }
        proxy_pass http://unix:${socket};
      }
    '';
  };
}
