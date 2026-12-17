package main

import (
	"testing"

	"github.com/kradalby/kra/promrules"
)

// A rule on a metric energyd does not export, or without its job, never fires right.
func TestAlertsQueryExportedMetrics(t *testing.T) {
	promrules.Check(t, promrules.Declared(t, "../..", "energyd_", ""), alertRules)
}
