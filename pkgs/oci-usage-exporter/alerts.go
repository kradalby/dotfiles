package main

import (
	"io"

	"github.com/kradalby/kra/promrules"
)

const job = promrules.Job

var (
	monthTotal  = `oci_usage_month_total{` + job + `}`
	lastSuccess = `oci_usage_last_success_seconds{` + job + `}`
	usageUp     = `oci_usage_up{` + job + `}`
	scrapeUp    = `up{` + job + `}`
)

var alertRules = []promrules.Rule{
	{
		Alert:  "OracleCostNonZero",
		Expr:   monthTotal + ` > 0`,
		For:    "15m",
		Labels: promrules.Severity("critical"),
		Annotations: promrules.About("Oracle account {{ $labels.account }} has spent {{ $value }} this month",
			"Oracle Cloud account {{ $labels.account }} reports nonzero cost this month; something has left the Always Free tier."),
	},
	{
		// Covers both failing queries and a wedged poller; the
		// exporter refreshes hourly on success.
		Alert:  "OracleUsageStale",
		Expr:   `time() - ` + lastSuccess + ` > 3 * 3600`,
		For:    "15m",
		Labels: promrules.Severity("warning"),
		Annotations: promrules.About("Oracle usage data for {{ $labels.account }} is stale",
			"The OCI usage exporter has not had a successful usage query for account {{ $labels.account }} in over 3 hours."),
	},
	{
		// oci_usage_up exists even when an account's first query fails,
		// before cost/last_success are created. Keep a scrape-level
		// canary too, in case the whole metric family disappears.
		Alert: "OracleUsageMetricsMissing",
		Expr: `((` + usageUp + ` unless on (job, instance, account) ` + monthTotal + `)` +
			` and on (job, instance) ` + scrapeUp + ` == 1)` +
			` or (` + scrapeUp + ` == 1 unless on (job, instance) (` + monthTotal + ` or ` + usageUp + `))`,
		For:    "1h",
		Labels: promrules.Severity("warning"),
		Annotations: promrules.About("OCI usage metrics missing{{ if $labels.account }} for {{ $labels.account }}{{ end }} on {{ $labels.instance }}",
			"oci_usage_month_total is absent for this account or scrape while the exporter is up; the Oracle cost and staleness alerts are blind."),
	},
}

func writeAlerts(w io.Writer, scrapeJob string) error {
	return promrules.Write(w, promrules.Bind("oci-usage", scrapeJob, alertRules))
}
