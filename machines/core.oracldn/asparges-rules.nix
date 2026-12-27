{ inputs, pkgs }:
cfg:
inputs.asparges.lib.prometheusRules {
  inherit pkgs;
  job = cfg.hostname;
  calendar = cfg.caldavFile != null || cfg.calendarURL != null;
}
