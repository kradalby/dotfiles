package main

import (
	"encoding/json"
	"os"
	"path/filepath"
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
