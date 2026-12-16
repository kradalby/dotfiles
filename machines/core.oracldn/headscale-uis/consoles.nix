{
  headscale-ui.entry = "/web/";
  headscale-admin.entry = "/admin/";
  headscale-piying.entry = "/dashboard/";
  headscale-munmun.entry = "/";
  headscale-web.entry = "/";
  headscale-webui.entry = "/";
  headplane = {
    entry = "/admin/";
    port = 63486;
    health = "/admin/healthz";
  };
  headscale-panel = {
    entry = "/panel/";
    port = 63488;
    health = "/panel/api/v1/readyz";
  };
  headscale-yoofi = {
    entry = "/";
    port = 63489;
    health = "/health";
  };
  panescale = {
    entry = "/";
    port = 63490;
    health = "/users";
  };
}
