package main

import (
	"encoding/json"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/grafana/grafana-foundation-sdk/go/dashboard"
	"github.com/stretchr/testify/require"
)

//nolint:staticcheck // v1 model required for portable file-based provisioning
func dashboardModel(t *testing.T, build func() (dashboard.Dashboard, error)) map[string]any {
	t.Helper()

	d, err := build()
	require.NoError(t, err)

	raw, err := json.Marshal(d)
	require.NoError(t, err)

	var out map[string]any
	require.NoError(t, json.Unmarshal(raw, &out))

	return out
}

// dashboardPanels flattens top-level panels and those nested in collapsed rows.
//
//nolint:staticcheck // v1 model required for portable file-based provisioning
func dashboardPanels(t *testing.T, build func() (dashboard.Dashboard, error)) []map[string]any {
	t.Helper()

	var out []map[string]any

	var walk func(items []any)
	walk = func(items []any) {
		for _, item := range items {
			p := item.(map[string]any)
			if p["type"] == "row" {
				nested, _ := p["panels"].([]any)
				walk(nested)

				continue
			}

			out = append(out, p)
		}
	}

	walk(dashboardModel(t, build)["panels"].([]any))
	require.NotEmpty(t, out)

	return out
}

func TestEveryBuilderProducesADashboard(t *testing.T) {
	for name, build := range builders {
		d, err := build()
		require.NoError(t, err, name)
		require.NotEmpty(t, d.Title, name)
		require.Contains(t, d.Tags, "generated", name)
	}
}

func TestRunWritesEachDashboardValidJSON(t *testing.T) {
	dir := t.TempDir()
	require.NoError(t, run(dir))

	for name, build := range builders {
		raw, err := os.ReadFile(filepath.Join(dir, name+".json"))
		require.NoError(t, err, name)

		var out map[string]any
		require.NoError(t, json.Unmarshal(raw, &out), name)
		require.Equal(t, dashboardModel(t, build)["uid"], out["uid"], name)
	}
}

func TestEveryDataPanelHasADescription(t *testing.T) {
	for name, build := range builders {
		for _, p := range dashboardPanels(t, build) {
			require.NotEmpty(t, p["description"], "%s: %v has no help text", name, p["title"])
		}
	}
}

// The convention wants a legend on every panel. Stat and table builders have no
// legend option, so they are the only exceptions.
func TestPanelsThatCanCarryALegendDo(t *testing.T) {
	for name, build := range builders {
		for _, p := range dashboardPanels(t, build) {
			switch p["type"] {
			case "stat", "table":
				continue
			}

			options, _ := p["options"].(map[string]any)
			legend, _ := options["legend"].(map[string]any)
			require.Equal(t, true, legend["showLegend"], "%s: %v (%v) has no legend", name, p["title"], p["type"])
		}
	}
}

// Grafana rejects queries with the same ID as duplicates, and an empty ID counts.
// The panel then shows an error and drops a series, which no build step catches.
func TestPanelsWithSeveralQueriesGiveEachAUniqueID(t *testing.T) {
	for name, build := range builders {
		for _, p := range dashboardPanels(t, build) {
			targets, _ := p["targets"].([]any)
			if len(targets) < 2 {
				continue
			}

			ids := map[string]bool{}

			for _, target := range targets {
				id, _ := target.(map[string]any)["refId"].(string)
				require.NotEmpty(t, id, "%s: %v has a query with no ID", name, p["title"])
				require.False(t, ids[id], "%s: %v repeats query ID %s", name, p["title"], id)
				ids[id] = true
			}
		}
	}
}

// Titles are the only label a tile has, so a tile must be wide enough to show one.
// Four columns still fits a short title, and six tiles then share one line.
func TestTilesAreWideEnoughForTheirTitles(t *testing.T) {
	for name, build := range builders {
		for _, p := range dashboardPanels(t, build) {
			if p["type"] != "stat" {
				continue
			}

			width := p["gridPos"].(map[string]any)["w"].(float64)
			require.GreaterOrEqual(t, width, 4.0, "%s: %v", name, p["title"])
		}
	}
}

// Go randomises map order; a builder that ranges over a map writes different
// JSON per build, which defeats review diffs and Nix reproducibility.
func TestBuildersAreDeterministic(t *testing.T) {
	for name, build := range builders {
		first, err := json.Marshal(dashboardModel(t, build))
		require.NoError(t, err)

		for range 20 {
			again, err := json.Marshal(dashboardModel(t, build))
			require.NoError(t, err)
			require.Equal(t, string(first), string(again), name)
		}
	}
}

// promSeries is one fixture series for promtool: a selector and its values in
// promtool's expanding notation ("1+0x10 _x5").
type promSeries struct {
	Series string `json:"series"`
	Values string `json:"values"`
}

// promCase evaluates a dashboard query at one time. want maps each result's
// labels, as promtool prints them, to its value; it must be the whole result.
type promCase struct {
	expr string
	vars map[string]string
	at   string
	want map[string]float64
}

// grafanaVars stands in for what Grafana substitutes before a query runs.
var grafanaVars = map[string]string{
	"$__rate_interval": "2m",
	"$__range":         "1h",
	"$host":            ".*",
	"$name":            ".*",
	"$site":            ".*",
}

// substitute fills in Grafana's variables; overrides replace them or any
// other text.
func substitute(expr string, overrides map[string]string) string {
	vars := maps.Clone(grafanaVars)
	maps.Copy(vars, overrides)

	pairs := []string{}
	for _, k := range slices.Sorted(maps.Keys(vars)) {
		pairs = append(pairs, k, vars[k])
	}

	return strings.NewReplacer(pairs...).Replace(expr)
}

// evalPromQL runs dashboard queries against fixtures scraped every minute.
func evalPromQL(t *testing.T, series []promSeries, cases ...promCase) {
	t.Helper()
	evalPromQLEvery(t, "1m", series, cases...)
}

// evalPromQLEvery runs dashboard queries with promtool against fixtures
// scraped every interval, so tests check what a query returns, not how it is
// spelled. promtool comes from PROMTOOL or PATH; the Nix build sets it, so
// the check never skips there.
func evalPromQLEvery(t *testing.T, interval string, series []promSeries, cases ...promCase) {
	t.Helper()

	promtool := os.Getenv("PROMTOOL")
	if promtool == "" {
		var err error
		if promtool, err = exec.LookPath("promtool"); err != nil {
			t.Skip("promtool not on PATH")
		}
	}

	type sample struct {
		Labels string  `json:"labels"`
		Value  float64 `json:"value"`
	}

	type exprTest struct {
		Expr       string   `json:"expr"`
		EvalTime   string   `json:"eval_time"`
		ExpSamples []sample `json:"exp_samples"`
	}

	tests := make([]exprTest, 0, len(cases))

	for _, c := range cases {
		samples := []sample{}
		for _, labels := range slices.Sorted(maps.Keys(c.want)) {
			samples = append(samples, sample{labels, c.want[labels]})
		}

		tests = append(tests, exprTest{substitute(c.expr, c.vars), c.at, samples})
	}

	raw, err := json.Marshal(map[string]any{
		"rule_files":          []string{},
		"evaluation_interval": "1m",
		"tests": []map[string]any{{
			"interval":         interval,
			"input_series":     series,
			"promql_expr_test": tests,
		}},
	})
	require.NoError(t, err)

	path := filepath.Join(t.TempDir(), "test.yaml")
	require.NoError(t, os.WriteFile(path, raw, 0o600))

	out, err := exec.CommandContext(t.Context(), promtool, "test", "rules", path).CombinedOutput()
	require.NoError(t, err, "%s", out)
}

// target finds a query by panel type, title and query ID; a grid's columns
// are found by name.
//
//nolint:staticcheck // v1 model required for portable file-based provisioning
func target(t *testing.T, build func() (dashboard.Dashboard, error), kind, title, query string) string {
	t.Helper()

	for _, p := range dashboardPanels(t, build) {
		if p["type"] != kind || p["title"] != title {
			continue
		}

		refID := query
		transformations, _ := p["transformations"].([]any)

		for _, tr := range transformations {
			opts, _ := tr.(map[string]any)["options"].(map[string]any)
			names, _ := opts["renameByName"].(map[string]any)

			for from, to := range names {
				if to == query {
					refID = strings.TrimPrefix(from, "Value #")
				}
			}
		}

		for _, tr := range p["targets"].([]any) {
			if tr := tr.(map[string]any); tr["refId"] == refID {
				return tr["expr"].(string)
			}
		}
	}

	t.Fatalf("%s %q has no query %q", kind, title, query)

	return ""
}
