package main

import (
	"github.com/grafana/grafana-foundation-sdk/go/cog"
	"github.com/grafana/grafana-foundation-sdk/go/cog/variants"
	"github.com/grafana/grafana-foundation-sdk/go/common"
	"github.com/grafana/grafana-foundation-sdk/go/dashboard"
	"github.com/grafana/grafana-foundation-sdk/go/statetimeline"
	"github.com/grafana/grafana-foundation-sdk/go/table"
)

const (
	alertmanagerVar = "alertmanager"
	infinityType    = "yesoreyeram-infinity-datasource"

	// Machines with full metrics: NixOS hosts in nodes, IncusOS hypervisors in
	// incus. Other jobs carry service names in host, so they never make rows.
	machineJobs = `job=~"nodes|incus"`

	// diskFilter is monitoring.nix's matcher for the disk alerts, copied so the
	// fullest-disk column agrees with them; a test keeps the two equal.
	diskFilter = `fstype!~"(tmpfs|ramfs|fuse.lxcfs|erofs|squashfs)",mountpoint!~"^/boot.?/?.*",mountpoint!~"^/var/lib/incus/(devices|storage-pools/[^/]+/virtual-machines)/.*"`

	// Backup age limits, as the restic and rustic alerts set them.
	resticLimit = "3 * 3600"
	jottaLimit  = "8 * 3600"
	rusticLimit = "3 * 86400"
)

func alertmanagerDS() common.DataSourceRef {
	return common.DataSourceRef{Type: new(infinityType), Uid: new("${" + alertmanagerVar + "}")}
}

// Every machine-scoped query starts from up, so a down machine keeps its row.
var (
	machineUp = exporterUp(onHost, "host")

	// status is 3 or 2 when the node exporter answers, 1 when only ping does
	// (the exporter broke, the machine lives), 0 when neither. IncusOS hosts are
	// not pinged, so for them up alone decides. group_left keeps site and kind:
	// a plain on (host) match would drop every label but host.
	status = exporterUp(onHost, "host, site, kind") + ` * 2 + on (host) group_left () (` +
		`max by (host) (` + sel("probe_success", onHost, `job="tailnet-ping"`) + `) or on (host) ` + machineUp + ` * 0)`

	cpuBusy = func(window string) string {
		return `100 * (1 - avg by (host) (rate(` + sel("node_cpu_seconds_total", onHost, `mode="idle"`) + `[` + window + `])))`
	}
	memUsed = `100 * (1 - max by (host) (` + sel("node_memory_MemAvailable_bytes", onHost) + `) / max by (host) (` + sel("node_memory_MemTotal_bytes", onHost) + `))`
	diskUse = `100 * max by (host) (1 - ` + sel("node_filesystem_avail_bytes", onHost, diskFilter) + ` / ` + sel("node_filesystem_size_bytes", onHost, diskFilter) + `)`
)

// restic names the machine in instance, so it is copied into host before any join.
func restic(extra ...string) string {
	return `label_replace(` + sel("restic_backup_last_success_timestamp_seconds", `instance=~"$host"`, extra...) + `, "host", "$1", "instance", "(.*)")`
}

// sqliteRepo names a sqlite job's row after its database.
func sqliteRepo(expr string) string {
	return `label_replace(` + expr + `, "repo", "sqlite $1", "backup", "(.*)")`
}

// sqlite reads a job's metric only while the job is expected, as the sqlite
// alerts do: a retired job's textfile lingers and would age forever.
func sqlite(metric string) string {
	return sqliteRepo(sel(metric, onHost) + ` and on (host, backup) ` + sel("sqlite_backup_expected", onHost))
}

// sqliteMissing is an expected job with no result yet, which has no age to
// show but is still a backup that is not there.
var sqliteMissing = sqliteRepo(sel("sqlite_backup_expected", onHost) + ` unless on (host, backup) ` + sel("sqlite_backup_last_success_timestamp_seconds", onHost))

// Laptops are not machines with rows, so $host does not filter them.
const laptops = `label_replace(rustic_backup_last_snapshot_timestamp_seconds, "repo", "rustic", "", "")`

var (
	machineStamps = restic() + ` or ` + sqlite("sqlite_backup_last_success_timestamp_seconds")
	machineLimits = restic(`repo!="jotta"`) + ` * 0 + ` + resticLimit +
		` or ` + restic(`repo="jotta"`) + ` * 0 + ` + jottaLimit +
		` or ` + sqlite("sqlite_backup_max_age_seconds")
	allStamps = machineStamps + ` or ` + laptops
	allLimits = machineLimits + ` or ` + laptops + ` * 0 + ` + rusticLimit
)

func backupAge(stamps string) string {
	return `time() - max by (host, repo) (` + stamps + `)`
}

// overdue is 1 for a backup older than its alert's limit, 0 otherwise.
func overdue(stamps, limits string) string {
	return backupAge(stamps) + ` > bool max by (host, repo) (` + limits + `)`
}

// missing is 1 for an expected backup with no result.
var missing = `(max by (host, repo) (` + sqliteMissing + `) * 0 + 1)`

func statusMapping() dashboard.ValueMapping {
	return states(map[string]string{"3": "up:text", "2": "up:text", "1": "exporter down:orange", "0": "down:red"})
}

// activeAlerts asks Alertmanager for what pages now. It has already applied
// silences and inhibit rules, which Prometheus' ALERTS does not know about.
func activeAlerts() *variants.UnknownDataqueryBuilder {
	column := func(selector, text, kind string) map[string]any {
		return map[string]any{"selector": selector, "text": text, "type": kind}
	}
	param := func(key, value string) map[string]any { return map[string]any{"key": key, "value": value} }

	return variants.NewUnknownDataqueryBuilderFromObject(variants.UnknownDataquery{
		"refId":      "A",
		"datasource": map[string]any{"type": infinityType, "uid": "${" + alertmanagerVar + "}"},
		"type":       "json",
		"source":     "url",
		"parser":     "backend", // required, or Infinity returns rows unparsed and the panel is empty
		"format":     "table",
		"url":        "/api/v2/alerts",
		"url_options": map[string]any{"method": "GET", "params": []map[string]any{
			param("active", "true"),
			param("silenced", "false"),
			param("inhibited", "false"),
			param("filter", `severity=~"critical|warning"`),
		}},
		"root_selector": "",
		"columns": []map[string]any{
			column("labels.severity", "Severity", "string"),
			column("labels.alertname", "Alert", "string"),
			column("labels.target", "Target", "string"),
			column("annotations.summary", "Summary", "string"),
			column("startsAt", "Since", "timestamp"),
		},
	})
}

func nowPanels() []cog.Builder[dashboard.Panel] {
	return []cog.Builder[dashboard.Panel]{
		count("Machines up", "Machines whose node exporter answers, and those whose does not. Down counts both dead machines and live ones with a broken exporter; the table below tells them apart.",
			promInstant(`count(`+machineUp+` == 1) or vector(0)`, "up"),
			promInstant(`count(`+machineUp+` == 0) or vector(0)`, "down")).
			Span(6).OverrideByName("down", colorBy(redFromOne())),
		count("Hypervisors down", "Incus hypervisors whose daemon does not answer. Every guest on one goes with it, and Alertmanager hides their alerts behind this one.",
			promInstant(`count(max by (host) (`+sel("up", onHost, `job="incus"`)+`) == 0) or vector(0)`, "down")).
			Span(6).OverrideByName("down", colorBy(redFromOne())),
		count("Backups", "Backups past the age their alert allows, laptops included; expected sqlite backups with no result yet; and the age of the oldest that has one. The Backups row says which.",
			promInstant(`sum(`+overdue(allStamps, allLimits)+`) or vector(0)`, "overdue"),
			promInstant(`count(`+missing+`) or vector(0)`, "no result"),
			promInstant(`max(`+backupAge(allStamps)+`)`, "oldest")).
			Span(6).
			OverrideByName("overdue", colorBy(redFromOne())).
			OverrideByName("no result", colorBy(redFromOne())).
			OverrideByName("oldest", []dashboard.DynamicConfigValue{unit("s")}),
		count("SLO budgets exhausted", "Error budgets at or below zero for their 30-day window, out of all budgets. Trends shows the worst per SLO and links to SLO detail.",
			promInstant(`count(slo:period_error_budget_remaining:ratio <= 0) or vector(0)`, "exhausted"),
			promInstant(`count(slo:period_error_budget_remaining:ratio)`, "of")).
			Span(6).OverrideByName("exhausted", colorBy(redFromOne())),
		table.NewPanelBuilder().
			Title("Alerts").
			Description("Critical and warning alerts Alertmanager would page on now: silenced and inhibited ones are left out, so one dead host shows as one alert, not its cascade. No data with no error mark in the header means nothing pages; with one, Alertmanager could not be read. Fleet-wide, whatever machines are selected. Target is the alert's target label, the machine it blames: for a backup alert that is the repository host, not the machine backing up, and blank for an off-fleet repository.").
			Datasource(alertmanagerDS()).
			Span(24).Height(8).
			WithTarget(activeAlerts()).
			SortBy(sortedBy("Severity", false)).
			OverrideByName("Severity", mapped(states(map[string]string{"critical": "critical:red", "warning": "warning:orange"}))).
			OverrideByName("Since", []dashboard.DynamicConfigValue{unit("dateTimeFromNow")}),
	}
}

func machinePanels() []cog.Builder[dashboard.Panel] {
	failedUnits := `count by (host) (` + sel("systemd_unit_state", onHost, `state="failed"`, `type!="scope"`) + ` > 0 or ` +
		sel("node_systemd_unit_state", onHost, `state="failed"`) + ` > 0) or on (host) (max by (host) (` +
		sel("systemd_unit_state", onHost) + `) or max by (host) (` + sel("node_systemd_unit_state", onHost) + `)) * 0`
	// A disk with SMART disabled reports healthy=0 and proves nothing, so it
	// is left out, as the SMART alert leaves it out.
	smartmon := sel("smartmon_device_smart_healthy", onHost) + ` and on (host, disk) ` + sel("smartmon_device_smart_enabled", onHost) + ` == 1`
	unhealthy := `count by (host) (` + sel("smartctl_device_smart_status", onHost) + ` != 1 or (` +
		smartmon + `) == 0 or ` +
		sel("zfs_pool_health", onHost) + ` != 0 or ` +
		sel("node_zfs_zpool_state", onHost, `state!="online"`) + ` == 1) or on (host) (max by (host) (` +
		sel("smartctl_device_smart_status", onHost) + `) or max by (host) (` +
		smartmon + `) or max by (host) (` +
		sel("zfs_pool_health", onHost) + `) or max by (host) (` +
		sel("node_zfs_zpool_state", onHost) + `)) * 0`
	nixos := sel("node_os_info", onHost, `id="nixos"`)
	// build_id is the nixpkgs revision. The fleet's most common one is the
	// reference; a tie picks either.
	drift := `group by (host) (` + nixos + ` unless on (build_id) topk(1, count by (build_id) (node_os_info{id="nixos"}))) or on (host) group by (host) (` + nixos + `) * 0`
	// The last time each machine answered, within the last 30 days; -1 beyond.
	// Each branch steps at its job's scrape interval, 60s for node exporters
	// and 30s for IncusOS's incus job, so a recovery of one scrape counts
	// unless jitter slips it between steps; a coarser step can skip it and
	// claim 30 days. The time is the step's, not the scrape's: the up filter
	// comes before timestamp(). Job stays until the outer max, so a machine
	// that changed job keeps its newest time; or would keep the first
	// branch's.
	nodesUp := sel("up", onHost, `job="nodes"`)
	lastUp := `max by (host) (last_over_time(timestamp(max by (host, job) (` + nodesUp + `) == 1)[30d:1m]) or ` +
		`last_over_time(timestamp(max by (host, job) (` + sel("up", onHost, `job="incus"`) + ` unless on (host) ` + nodesUp + `) == 1)[30d:30s]))`
	downFor := `(time() - ` + lastUp + ` and on (host) ` + machineUp + ` == 0) or on (host) (` + machineUp + ` == 0) * 0 - 1 or on (host) ` + machineUp + ` * 0`

	return []cog.Builder[dashboard.Panel]{
		grid("Machines", "One row per machine, down ones first; a down machine keeps its row. Status is exporter down when the machine still answers ping but its node exporter does not, and down when neither answers. Problem columns come first, and a cell is coloured only when it needs a look. Late backups and disk health use the alerts' limits; the Backups row has ages. Nixpkgs marks a machine whose nixpkgs revision differs from the fleet's most common; it reads the OS build ID, which names nixpkgs, not the system, so a machine that missed a deploy on the same nixpkgs looks current. Failing probes are services this machine backs that do not answer. Click a machine for Node Exporter Full, a hypervisor for the Incus dashboard.",
			cell{"Status", status, mapped(statusMapping())},
			// Plain text: Status already says down, in red.
			cell{"Down for", downFor, []dashboard.DynamicConfigValue{unit("s"), {Id: "mappings", Value: []dashboard.ValueMapping{states(map[string]string{"0": ":text", "-1": "over 30 days:text"})}}}},
			cell{"Failed units", failedUnits, textColored(redFromOne())},
			cell{"Disk health", unhealthy, append(textColored(redFromOne()), dashboard.DynamicConfigValue{Id: "mappings", Value: []dashboard.ValueMapping{states(map[string]string{"0": "ok:text"})}})},
			// Any probe naming a machine as its target: the generic tiers and
			// dedicated ones such as the Jotta offsite path.
			cell{"Failing probes", `sum by (host) (label_replace(` + sel("probe_success", `target=~"$host"`) + ` == bool 0, "host", "$1", "target", "(.+)"))`, textColored(redFromOne())},
			cell{"Late backups", `sum by (host) (` + overdue(machineStamps, machineLimits) + ` or on (host, repo) ` + missing + `)`, textColored(redFromOne())},
			cell{"CPU", cpuBusy("5m"), percentCell()},
			cell{"Memory", memUsed, percentCell()},
			cell{"Fullest disk", diskUse, percentCell()},
			cell{"Uptime", `time() - max by (host) (` + sel("node_boot_time_seconds", onHost) + `)`, []dashboard.DynamicConfigValue{unit("s")}},
			cell{"Nixpkgs", drift, mapped(states(map[string]string{"0": ":text", "1": "differs:orange"}))},
			// Last, so the hypervisor column it brings sits at the right edge.
			cell{"guest", `group by (host, hypervisor) (` + sel("up", onHost, `job="nodes"`, `hypervisor!=""`) + `)`, hidden()},
			cell{"exporter", exporterOf(onHost), hidden()},
		).
			Height(19).
			OverrideByName("host", keyColumn("Machine", nodeExporterFull())).
			OverrideByName("hypervisor", keyColumn("Hypervisor", map[string]any{"title": "Incus on ${__value.raw}", "url": "/d/" + incusUID + "/incus?${__url_time_range}&${datasource:queryparam}&var-host=${__value.raw}"})).
			OverrideByName("site", []dashboard.DynamicConfigValue{{Id: "displayName", Value: "Site"}}).
			OverrideByName("kind", []dashboard.DynamicConfigValue{{Id: "displayName", Value: "Kind"}}).
			OverrideByName("job", hidden()).
			OverrideByName("instance", hidden()).
			SortBy(sortedBy("Status", false, "Machine")),
	}
}

func backupPanels() []cog.Builder[dashboard.Panel] {
	return []cog.Builder[dashboard.Panel]{
		grid("Backups", "Age of the last successful backup per machine and repository, oldest first. Laptops are included whatever machines are selected. Restic repos are named after their destination, sqlite ones after the database; a sqlite job counts while it is expected, and one with no result yet shows no age. Overdue uses the same limits as the alerts: restic 3h, jotta 8h, laptops 3 days, sqlite its own maximum age.",
			cell{"Age", backupAge(allStamps), []dashboard.DynamicConfigValue{unit("s")}},
			cell{"Overdue", overdue(allStamps, allLimits) + ` or on (host, repo) ` + missing + ` * 2`, mapped(states(map[string]string{"0": ":text", "1": "overdue:red", "2": "no result:red"}))},
		).
			Height(12).
			SortBy(sortedBy("Age", true)),
	}
}

func trendPanels() []cog.Builder[dashboard.Panel] {
	// The five highest over the whole range, then those five over time. topk at
	// each step would swap machines in and out and fill the legend.
	busiest := func(expr, window string) string {
		return expr + ` and on (host) topk(5, avg_over_time((` + expr + `)[$__range:` + window + `] @ end()))`
	}

	return []cog.Builder[dashboard.Panel]{
		statetimeline.NewPanelBuilder().
			Title("Presence").
			Description("Each machine's status over time, as the Machines table computes it now. Orange is alive with a broken exporter, red is down. Machines retired from the scrape config vanish once their series go stale.").
			Datasource(promDS()).
			Span(24).Height(12).
			Legend(simpleLegend()).
			ShowValue(common.VisibilityModeNever).
			Mappings([]dashboard.ValueMapping{states(map[string]string{"3": "up:green", "2": "up:green", "1": "exporter down:orange", "0": "down:red"})}).
			// By host alone: site and kind arrived mid-history, and each label
			// set would draw the same machine as a second track.
			WithTarget(prom(`max by (host) (`+status+`)`, "{{host}}").RefId("A")),
		chart("Busiest CPU", "CPU busy on the five machines busiest over the range. A machine pinned near 100% for long is starving its services.", "percent", 8,
			prom(busiest(cpuBusy("$__rate_interval"), "5m"), "{{host}}")).Height(12).
			Min(0).Max(100),
		chart("Fullest memory", "Memory in use on the five machines fullest over the range. Sustained use above 90% ends in the OOM killer.", "percent", 8,
			prom(busiest(memUsed, "5m"), "{{host}}")).Height(12).
			Min(0).Max(100),
		chart("Fullest disks", "The fullest filesystem on the five machines fullest over the range, filtered as the disk alerts filter. A steady climb predicts a full disk.", "percent", 8,
			prom(busiest(diskUse, "5m"), "{{host}}")).Height(12).
			Min(0).Max(100),
		chart("SLO budget remaining", "Error budget left in the 30-day window for each SLO, its worst job or probe. Below zero is exhausted; the line stops at -100%, since how far past matters less than that it is. SLO detail shows burn rates.", "percentunit", 24,
			prom(`clamp_min(min by (sloth_slo) (slo:period_error_budget_remaining:ratio), -1)`, "{{sloth_slo}}")).
			Height(8).FillOpacity(0).
			Legend(legend("lastNotNull", "min").Placement(common.LegendPlacementRight)).
			Links([]cog.Builder[dashboard.DashboardLink]{dashboard.NewDashboardLinkBuilder("SLO detail").Url("/d/slo-detail?${__url_time_range}")}),
	}
}

// buildFleet assembles the page an operator opens first: what pages now, one
// row per machine, backups and trends. Detail lives in the dashboards it links.
//
//nolint:staticcheck // v1 model required for portable file-based provisioning
func buildFleet() (dashboard.Dashboard, error) {
	headerLink := func(title, tooltip, url string) abovePanels {
		return abovePanels{dashboard.NewDashboardLinkBuilder(title).
			Type(dashboard.DashboardLinkTypeLink).
			Icon("dashboard").
			Tooltip(tooltip).
			Url(url).
			KeepTime(true)}
	}

	b := dashboard.NewDashboardBuilder("Fleet").
		Uid("fleet").
		Description("Every machine at a glance: what pages now, one row per machine, backups and trends. Generated from pkgs/dashboards.").
		Tags([]string{"fleet", "nix", "generated"}).
		Refresh("1m").
		Time("now-24h", "now").
		Link(headerLink("Node Exporter Full", "Host hardware: disks, network, temperatures", "/d/"+nodeExporterFullUID)).
		Link(headerLink("Incus", "Hypervisors and their VMs", "/d/"+incusUID)).
		Link(headerLink("SLO detail", "Burn rates per SLO", "/d/slo-detail")).
		WithVariable(promVariable()).
		WithVariable(dashboard.NewDatasourceVariableBuilder(alertmanagerVar).
			Label("Alertmanager").
			Type(infinityType).
			Regex("/^Alertmanager$/").
			Hide(dashboard.VariableHideHideVariable)).
		// A machine without the label is kept by .*, so All shows every machine
		// even for history from before site existed.
		WithVariable(pickMany("site", "Site", `label_values(`+sel("up", machineJobs)+`, site)`).AllValue(".*")).
		// Driven by up, so a down machine stays selectable. No custom All: it
		// expands to the listed machines, which keeps other hosts out of rows.
		WithVariable(pickMany("host", "Machine", `label_values(`+sel("up", machineJobs, `site=~"$site"`)+`, host)`))

	return withRows(b, []row{
		{"Now", false, "", nowPanels()},
		{"Machines", false, "", machinePanels()},
		{"Backups", false, "", backupPanels()},
		{"Trends", false, "", trendPanels()},
	}).Build()
}
