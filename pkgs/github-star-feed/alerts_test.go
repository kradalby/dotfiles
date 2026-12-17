package main

import (
	"testing"

	"github.com/kradalby/kra/promrules"
)

// A rule on a metric this exporter does not export, or without its job, never fires right.
func TestAlertsQueryExportedMetrics(t *testing.T) {
	promrules.Check(t, promrules.Declared(t, ".", "github_star_feed_", ""), alertRules)
}
