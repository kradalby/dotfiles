package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

func fleetJSON(t *testing.T) string {
	t.Helper()

	raw, err := json.Marshal(dashboardModel(t, buildFleet))
	require.NoError(t, err)

	return string(raw)
}

// fleetExprs lists every PromQL query of the fleet dashboard by panel title.
func fleetExprs(t *testing.T) map[string][]string {
	t.Helper()

	out := map[string][]string{}

	for _, p := range dashboardPanels(t, buildFleet) {
		targets, _ := p["targets"].([]any)
		for _, target := range targets {
			if expr, ok := target.(map[string]any)["expr"].(string); ok {
				out[p["title"].(string)] = append(out[p["title"].(string)], expr)
			}
		}
	}

	require.NotEmpty(t, out)

	return out
}

func fleetPanel(t *testing.T, title string) map[string]any {
	t.Helper()

	for _, p := range dashboardPanels(t, buildFleet) {
		if p["title"] == title {
			return p
		}
	}

	t.Fatalf("panel %q not found", title)

	return nil
}

func TestFleetIdentity(t *testing.T) {
	m := dashboardModel(t, buildFleet)
	require.Equal(t, "fleet", m["uid"])

	vars := map[string]bool{}
	for _, v := range m["templating"].(map[string]any)["list"].([]any) {
		vars[v.(map[string]any)["name"].(string)] = true
	}

	require.Equal(t, map[string]bool{"datasource": true, "alertmanager": true, "site": true, "host": true}, vars)
}

func TestFleetRowsFollowThePlan(t *testing.T) {
	var rows []string

	for _, item := range dashboardModel(t, buildFleet)["panels"].([]any) {
		if p := item.(map[string]any); p["type"] == "row" {
			rows = append(rows, p["title"].(string))
		}
	}

	require.Equal(t, []string{"Now", "Machines", "Backups", "Trends"}, rows)
}

// A down machine has no node_* series, only its up. Rows keyed on up keep it,
// and sorting by status ascending puts it first.
func TestFleetMachineRowsComeFromUpWithDownFirst(t *testing.T) {
	p := fleetPanel(t, "Machines")
	first := p["targets"].([]any)[0].(map[string]any)["expr"].(string)
	require.Contains(t, first, `up{host=~"$host",job="nodes"}`)

	sortBy := p["options"].(map[string]any)["sortBy"].([]any)[0].(map[string]any)
	require.Equal(t, "Status", sortBy["displayName"])
	require.Equal(t, false, sortBy["desc"])
}

// gigabuilder is in both nodes and incus. Up from either job would call it up
// while its node exporter is dead, so the incus job counts only for hosts
// with no node exporter.
func TestFleetNodeExporterDecidesUp(t *testing.T) {
	seen := 0

	for title, exprs := range fleetExprs(t) {
		for _, expr := range exprs {
			require.NotContains(t, expr, machineJobs, "%s: %s", title, expr)

			if strings.Contains(expr, `job="incus"`) && strings.Contains(expr, `job="nodes"`) {
				seen++

				require.Contains(t, expr, `job="incus"} unless on (host) up{host=~"$host",job="nodes"}`, "%s: %s", title, expr)
			}
		}
	}

	require.Positive(t, seen)
}

// Site and kind come from the status query's labels. A one-to-one match on
// host alone would strip them before the table sees them.
func TestFleetStatusKeepsSiteAndKind(t *testing.T) {
	first := fleetPanel(t, "Machines")["targets"].([]any)[0].(map[string]any)["expr"].(string)
	require.Contains(t, first, "by (host, site, kind)")
	require.Contains(t, first, "on (host) group_left ()")
}

// nodename repeats across sites, so keying on it merges different machines.
func TestFleetNeverKeysOnNodename(t *testing.T) {
	require.NotContains(t, fleetJSON(t), "nodename")
}

// restic carries the machine in instance; without copying it into host its
// rows would not join the machine they belong to.
func TestFleetResticIsNormalisedToHost(t *testing.T) {
	seen := 0

	for title, exprs := range fleetExprs(t) {
		for _, expr := range exprs {
			for _, part := range strings.Split(expr, "restic_backup_last_success_timestamp_seconds")[1:] {
				seen++

				require.True(t, strings.Contains(part, `"host", "$1", "instance"`), "%s: restic not relabelled in %q", title, expr)
			}
		}
	}

	require.Positive(t, seen)
}

// NixOS hosts ship node_* in nodes and IncusOS ones in incus, so a job matcher
// blanks one of them.
func TestFleetNodeSeriesJoinOnHostNotJob(t *testing.T) {
	for title, exprs := range fleetExprs(t) {
		for _, expr := range exprs {
			if strings.Contains(expr, "node_") {
				require.NotContains(t, expr, "job=", "%s: %s", title, expr)
			}
		}
	}
}

// Alertmanager has applied silences and inhibit rules; ALERTS has not, so a
// dead host would show its whole cascade.
func TestFleetAlertsComeFromAlertmanager(t *testing.T) {
	require.NotContains(t, fleetJSON(t), "ALERTS")

	p := fleetPanel(t, "Alerts")
	require.Equal(t, "${alertmanager}", p["datasource"].(map[string]any)["uid"])

	params := map[string]string{}
	for _, item := range p["targets"].([]any)[0].(map[string]any)["url_options"].(map[string]any)["params"].([]any) {
		kv := item.(map[string]any)
		params[kv["key"].(string)] = kv["value"].(string)
	}

	require.Equal(t, "false", params["silenced"])
	require.Equal(t, "false", params["inhibited"])
	require.Equal(t, "true", params["active"])
}

// The provisioned Alertmanager datasource is found by name, as energyd's is.
func TestFleetAlertmanagerVariableFindsTheProvisionedDatasource(t *testing.T) {
	for _, v := range dashboardModel(t, buildFleet)["templating"].(map[string]any)["list"].([]any) {
		if v := v.(map[string]any); v["name"] == alertmanagerVar {
			require.Equal(t, infinityType, v["query"])
			require.Equal(t, "/^Alertmanager$/", v["regex"])

			return
		}
	}

	t.Fatal("variable not found")
}

func TestFleetPrometheusPanelsUseTheDatasourceVariable(t *testing.T) {
	for _, p := range dashboardPanels(t, buildFleet) {
		if p["title"] == "Alerts" {
			continue
		}

		require.Equal(t, "${datasource}", p["datasource"].(map[string]any)["uid"], p["title"])
	}
}

// Every machine query is scoped by $host, whose All lists only machines with
// rows; unscoped, service-named hosts and laptops would add rows. Laptops'
// backups and SLOs belong to no machine and are the exceptions.
func TestFleetMachineQueriesAreScopedToHost(t *testing.T) {
	for title, exprs := range fleetExprs(t) {
		for _, expr := range exprs {
			if strings.Contains(expr, "slo:") {
				continue
			}

			require.Contains(t, expr, `"$host"`, "%s: %s", title, expr)
		}
	}
}

// monitoringNix is the alert rules' source, which fleet.go copies from.
func monitoringNix(t *testing.T) string {
	t.Helper()

	path := os.Getenv("MONITORING_NIX")
	if path == "" {
		path = "../../machines/core.oracldn/monitoring.nix"
	}

	src, err := os.ReadFile(path)
	require.NoError(t, err)

	return string(src)
}

// The fullest-disk column must agree with the disk alerts.
func TestFleetDiskFilterMatchesTheAlerts(t *testing.T) {
	require.Contains(t, monitoringNix(t), "diskFilter = ''"+diskFilter+"'';")
	require.Contains(t, strings.Join(fleetExprs(t)["Machines"], "\n"), diskFilter)
}

// Overdue must flip when the backup alerts would fire, not at limits of its own.
func TestFleetBackupLimitsMatchTheAlerts(t *testing.T) {
	src := monitoringNix(t)
	require.Contains(t, src, `time() - restic_backup_last_success_timestamp_seconds{repo!="jotta"} > `+resticLimit)
	require.Contains(t, src, `time() - restic_backup_last_success_timestamp_seconds{repo="jotta"} > `+jottaLimit)
	require.Contains(t, src, `time() - rustic_backup_last_snapshot_timestamp_seconds > `+rusticLimit)
}

func TestFleetLinksDown(t *testing.T) {
	raw := fleetJSON(t)
	require.Contains(t, raw, "/d/"+nodeExporterFullUID+"?${__url_time_range}\\u0026var-job=${__data.fields.job}\\u0026var-node=${__data.fields.instance}")
	require.Contains(t, raw, "/d/"+incusUID+"/incus?")
	require.Contains(t, raw, "var-host=${__value.raw}")
	require.Contains(t, raw, "/d/slo-detail")
}

func TestFleetHasNoPieCharts(t *testing.T) {
	for _, p := range dashboardPanels(t, buildFleet) {
		require.NotEqual(t, "piechart", p["type"], p["title"])
	}
}

// fleetMachines is five machines at 60m. m1 has a SMART-disabled disk, which
// proves nothing, a current sqlite job and a retired one whose textfile
// lingers; m2 a failing disk and an expected sqlite job with no result; m3 a
// healthy disk, and its up series gains site mid-history, as at the label
// rollout. core-tjoda backs the Jotta probe, which fails. m4 answered for two
// minutes, at 42m and 43m, between longer outages.
var fleetMachines = []promSeries{
	{`up{job="nodes",host="m1"}`, "1x60"},
	{`up{job="nodes",host="m2"}`, "1x60"},
	{`up{job="nodes",host="m3"}`, "1x30"},
	{`up{job="nodes",host="m3",site="s"}`, "_x31 1x29"},
	{`up{job="nodes",host="core-tjoda"}`, "1x60"},
	{`up{job="nodes",host="m4"}`, "1x20 0x20 1x1 0x18"},
	{`smartmon_device_smart_healthy{host="m1",disk="sda"}`, "0x60"},
	{`smartmon_device_smart_enabled{host="m1",disk="sda"}`, "0x60"},
	{`smartmon_device_smart_healthy{host="m2",disk="sda"}`, "0x60"},
	{`smartmon_device_smart_enabled{host="m2",disk="sda"}`, "1x60"},
	{`smartmon_device_smart_healthy{host="m3",disk="sda"}`, "1x60"},
	{`smartmon_device_smart_enabled{host="m3",disk="sda"}`, "1x60"},
	{`probe_success{job="restic-jotta-probe",host="restic-jotta",target="core-tjoda"}`, "0x60"},
	{`probe_success{job="tcp-probes",host="svc",target="core-tjoda"}`, "1x60"},
	{`sqlite_backup_expected{host="m1",backup="x.db"}`, "1x60"},
	{`sqlite_backup_last_success_timestamp_seconds{host="m1",backup="x.db"}`, "0x60"},
	{`sqlite_backup_max_age_seconds{host="m1",backup="x.db"}`, "7200x60"},
	{`sqlite_backup_last_success_timestamp_seconds{host="m1",backup="old.db"}`, "0x60"},
	{`sqlite_backup_max_age_seconds{host="m1",backup="old.db"}`, "60x60"},
	{`sqlite_backup_expected{host="m2",backup="y.db"}`, "1x60"},
}

func TestFleetMachineColumnsMatchTheAlerts(t *testing.T) {
	col := func(name string) string { return target(t, buildFleet, "table", "Machines", name) }
	backups := func(q string) string { return target(t, buildFleet, "stat", "Backups", q) }

	evalPromQL(t, fleetMachines,
		promCase{expr: col("Disk health"), at: "60m", want: map[string]float64{`{host="m2"}`: 1, `{host="m3"}`: 0}},
		promCase{expr: col("Failing probes"), at: "60m", want: map[string]float64{`{host="core-tjoda"}`: 1}},
		promCase{expr: col("Late backups"), at: "60m", want: map[string]float64{`{host="m1"}`: 0, `{host="m2"}`: 1}},
		promCase{expr: target(t, buildFleet, "table", "Backups", "Overdue"), at: "60m", want: map[string]float64{
			`{host="m1", repo="sqlite x.db"}`: 0,
			`{host="m2", repo="sqlite y.db"}`: 2,
		}},
		promCase{expr: backups("A"), at: "60m", want: map[string]float64{"{}": 0}},
		promCase{expr: backups("B"), at: "60m", want: map[string]float64{"{}": 1}},
		// promtool caps the samples a test query may load, below a 30-day
		// subquery at a one-minute step; the fixture is shorter anyway.
		promCase{expr: col("Down for"), vars: map[string]string{"[30d:": "[2h:"}, at: "60m", want: map[string]float64{
			`{host="m1"}`: 0, `{host="m2"}`: 0, `{host="m3"}`: 0, `{host="core-tjoda"}`: 0,
			`{host="m4"}`: 17 * 60,
		}},
	)
}

// IncusOS hosts report up only through the incus job, every 30s. inc
// answered one scrape, at 20m30s, between failures.
func TestFleetDownForSeesOneIncusScrape(t *testing.T) {
	evalPromQLEvery(t, "30s", []promSeries{{`up{job="incus",host="inc"}`, "0x40 1 0x18"}},
		promCase{expr: target(t, buildFleet, "table", "Machines", "Down for"), vars: map[string]string{"[30d:": "[2h:"}, at: "29m", want: map[string]float64{
			`{host="inc"}`: 510,
		}})
}

// mv left the node exporter at 10m for IncusOS, answered there from 20m to
// 25m, then failed. Its newest answer counts, not its node exporter's.
func TestFleetDownForSurvivesAJobChange(t *testing.T) {
	evalPromQLEvery(t, "30s", []promSeries{
		{`up{job="nodes",host="mv"}`, "1x20"},
		{`up{job="incus",host="mv"}`, "_x40 1x10 0x30"},
	}, promCase{expr: target(t, buildFleet, "table", "Machines", "Down for"), vars: map[string]string{"[30d:": "[2h:"}, at: "40m", want: map[string]float64{
		`{host="mv"}`: 900,
	}})
}

// One track per machine, even while its series change labels.
func TestFleetPresenceIsOneTrackPerMachine(t *testing.T) {
	presence := target(t, buildFleet, "state-timeline", "Presence", "A")
	evalPromQL(t, fleetMachines, promCase{expr: presence, at: "33m", want: map[string]float64{
		`{host="m1"}`: 2, `{host="m2"}`: 2, `{host="m3"}`: 2, `{host="core-tjoda"}`: 2, `{host="m4"}`: 0,
	}})
}
