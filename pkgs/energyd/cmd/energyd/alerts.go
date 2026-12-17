package main

import (
	"io"

	"github.com/kradalby/kra/promrules"
)

const job = promrules.Job

var (
	newestDay  = `energyd_newest_supplier_day_timestamp_seconds{` + job + `}`
	tomorrow   = `energyd_tomorrow_price_hours{` + job + `}`
	drift      = `energyd_computed_error_ratio{` + job + `}`
	blocked    = `energyd_supplier_login_blocked{` + job + `}`
	apiChanged = `energyd_supplier_api_version_changed{` + job + `}`
)

func lastSuccess(source string) string {
	return `energyd_source_last_success_timestamp_seconds{` + job + `,source="` + source + `"}`
}

var alertRules = []promrules.Rule{
	{
		// Delivery runs about a day late, so a day's midnight is two days
		// old just before the next one lands; four means NextEnergy has
		// stopped answering. The metric is absent until the first read.
		Alert: "EnergydSupplierStale",
		Expr:  `time() - ` + newestDay + ` > 4 * 86400 or absent(` + newestDay + `)`,
		For:   "12h", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("NextEnergy data is stale",
			"energyd has no NextEnergy day newer than four days, so costs are computed estimates only. Check login, API version and the grid operator's delivery."),
	},
	{
		// energyd stops trying after one rejection, because retrying a bad
		// password could lock the account. Fixing it needs a person.
		Alert: "EnergydLoginBlocked",
		Expr:  blocked + ` == 1`,
		For:   "5m", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("NextEnergy rejected the login",
			"energyd stopped logging in for a day so it cannot lock the account. Check secrets/energyd.age, then run systemctl start energyd-unblock and restart energyd."),
	},
	{
		// A stale apiVersion answers HTTP 200 with empty data, so nothing
		// else notices. Bump the version in pkgs/energyd/nextenergy/client.go.
		Alert: "EnergydApiVersionChanged",
		Expr:  apiChanged + ` == 1`,
		For:   "10m", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("NextEnergy changed an API version",
			"energyd's hard-coded apiVersion is stale; update pkgs/energyd/nextenergy/client.go from the app's public scripts."),
	},
	{
		// Prices publish around 12:00 UTC. PromQL has UTC hours only, and
		// the window ends before local midnight, when "tomorrow" rolls over
		// and is empty again by nature.
		Alert: "EnergydTomorrowPricesMissing",
		Expr:  tomorrow + ` == 0 and on () (hour() >= 14 and hour() < 22)`,
		For:   "1h", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("Tomorrow's energy prices are missing",
			"EnergyZero has not published tomorrow's prices through energyd two hours after the market result."),
	},
	{
		// Thresholds follow each source's cadence. The absent() arm is the
		// canary for a rename or a source that never once succeeded.
		Alert: "EnergydSourceStale",
		Expr: `time() - ` + lastSuccess("meter") + ` > 1800` +
			` or time() - ` + lastSuccess("prices") + ` > 3 * 3600` +
			` or time() - ` + lastSuccess("nextenergy") + ` > 86400` +
			` or time() - ` + lastSuccess("weather") + ` > 2 * 86400` +
			` or absent(` + lastSuccess("meter") + `)` +
			` or absent(` + lastSuccess("prices") + `)` +
			` or absent(` + lastSuccess("weather") + `)`,
		For: "15m", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("energyd source {{ $labels.source }} is stale",
			"energyd has not read {{ $labels.source }} successfully within its normal cadence. Check the service log."),
	},
	{
		// Success is per process, and a restart inside the hour after the
		// last login waits out login spacing, so this needs a long wait.
		Alert: "EnergydSupplierNeverRead",
		Expr:  `absent(` + lastSuccess("nextenergy") + `)`,
		For:   "2h", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("energyd has not read NextEnergy since it started",
			"energyd has no successful NextEnergy read in this process. Check its credentials in secrets/energyd.age and the service log."),
	},
	{
		// Computed electricity tracks NextEnergy within a fraction of a
		// percent. A lasting gap means a rate or the price feed moved.
		Alert: "EnergydComputedDrift",
		Expr:  drift + ` > 0.05`,
		For:   "2d", Labels: promrules.Severity("warning"),
		Annotations: promrules.About("Computed energy cost has drifted from NextEnergy's",
			"Computed electricity differs from NextEnergy's figures by {{ $value | humanizePercentage }} over the last week."),
	},
}

func writeAlerts(w io.Writer, scrapeJob string) error {
	return promrules.Write(w, promrules.Bind("energyd", scrapeJob, alertRules))
}
