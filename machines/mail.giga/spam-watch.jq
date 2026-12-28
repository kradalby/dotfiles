# Only fixed labels leave the journal. Training samples and verdicts are different events.
def events:
  if .MESSAGE | startswith("AI spam verdict") then
    (if .TYPE == "automatic" then "automatic" elif .TYPE == "shadow" then "shadow" else "unknown_mode" end),
    (if (.PROBABILITY | tonumber) >= 0.85 then "high" else empty end),
    (if (.ELAPSED | tonumber) > 4500 then "slow" else empty end)
  elif .MESSAGE | startswith("AI API error") then "api_error"
  elif .MESSAGE | startswith("AI model circuit breaker open") then "breaker"
  elif .MESSAGE | startswith("Spam classifier training completed") then "trained"
  elif .MESSAGE | startswith("Spam classifier model not ready") then "not_ready"
  elif .MESSAGE | startswith("Training sample not found") then "missing_sample"
  elif .MESSAGE | startswith("Possible spam message ingested") then "junk"
  elif .MESSAGE | startswith("Message ingested") then "normal"
  else empty end;

[.[] | {ts: (.__REALTIME_TIMESTAMP | tonumber / 1000000), key: events}] as $data |
if ($data | length) == 0 then error("no filter telemetry") else
  ([$data[] | select(.key == "trained") | .ts] | max // 0) as $last |
  "# HELP stalwart_watch_last_training_seconds Unix time of the last completed local training run.",
  "# TYPE stalwart_watch_last_training_seconds gauge",
  "stalwart_watch_last_training_seconds \($last)",
  "# HELP stalwart_watch_collected_seconds Unix time of the last successful journal read.",
  "# TYPE stalwart_watch_collected_seconds gauge",
  "stalwart_watch_collected_seconds \($now)",
  "# HELP stalwart_watch_events Stalwart events during each rolling window.",
  "# TYPE stalwart_watch_events gauge",
  (["6h",0,6], ["24h",0,24], ["prior24h",24,48] |
   . as [$window,$from,$to] |
   (reduce ($data[] | select(.ts > $now-3600*$to and .ts <= $now-3600*$from)) as $row
     ({}; .[$row.key] += 1)) as $counts |
   ("automatic","shadow","high","slow","unknown_mode","api_error","breaker","trained","not_ready","missing_sample","junk","normal") as $event |
   "stalwart_watch_events{window=\"\($window)\",event=\"\($event)\"} \($counts[$event] // 0)")
end
