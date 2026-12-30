# energyd

Ledger of what energy costs this home. It reads NextEnergy's app backend, EnergyZero day-ahead prices, the HomeWizard P1 meter and yr.no weather into SQLite. It serves `/metrics` and a JSON API on localhost for Prometheus and Grafana's Infinity datasource. The Leiden dashboard that charts it lives in `pkgs/dashboards`, because it charts other services too.

NextEnergy has no customer API. The client speaks the app's undocumented protocol, and may break without notice.

## Money

- NextEnergy's day totals are what it reports. They land about a day late and can be corrected, so each poll re-reads the last week.
- Everything else is computed: `kWh x ((hour mean price + fee) x VAT + tax)`, with fee and tax read from the account.
- Daily figures are not the bill. The contract-years panel shows the difference.

## Run

```sh
nix develop --command go test ./...
direnv exec . go run ./cmd/energyd --db-path /tmp/energyd.db
```

`.envrc` loads `NEXTENERGY_USERNAME` and `NEXTENERGY_PASSWORD` from setec. Production reads them from `secrets/energyd.age`.

One rejected login stops login attempts for a day, so a wrong password cannot lock the account. The block survives restarts. To clear it after fixing the credentials:

```sh
systemctl start energyd-unblock
systemctl restart energyd
```

Without credentials the service still reads the meter, prices and weather.

## Backfill

```sh
systemctl start energyd-backfill
```

It goes back to the contract start, newest day first, at about one NextEnergy call per 5 seconds, and stops at the first failure. Starting it again resumes at the newest missing day. It waits if the service logged in during the last hour.

A poll already fills gaps in the last 60 days, for prices the last 7. Only a longer outage needs this.

## When NextEnergy changes its app

A stale `apiVersion` answers HTTP 200 with empty data. energyd then reads the new one from the app's public scripts, logs `adopted a new NextEnergy apiVersion` and goes on. The versions in `nextenergy/client.go` are only the first ones tried.

A new version can come with a new answer. energyd refuses a reply that lacks a field it reads, and stores nothing from it.

`EnergydProtocolChanged` means it could not adapt. The log names the action or field. To fix it:

1. Fetch `https://mijn.nextenergy.nl/Mobile_EnergyNext/moduleservices/moduleinfo` and find the screen's current script under `manifest.urlVersions`. A renamed screen usually has a new suffix, such as `_v3`.
2. Find the action's `callDataAction` or `callServerAction` in that script, and its reply fields in the `.model.js` scripts.
3. Update the `action` and the fields it needs in `nextenergy/client.go`.

## Weather

New days come from yr.no (MET Norway's Locationforecast). It only looks forward and has no past for this location, so energyd keeps each hour's last forecast and builds the daily mean from those hours. Past days it never saw come from Open-Meteo's archive, during a backfill only, and that never replaces a stored day.

## Schema

`db/schema.sql` is the source of truth. After changing a query or the schema, run:

```sh
nix run nixpkgs#sqlc -- generate
```

No personal data belongs in the database, and `TestSchemaHoldsNoPersonalData` enforces that.
