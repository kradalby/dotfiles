package main

import (
	"github.com/grafana/grafana-foundation-sdk/go/cog"
	"github.com/grafana/grafana-foundation-sdk/go/common"
	"github.com/grafana/grafana-foundation-sdk/go/dashboard"
	"github.com/grafana/grafana-foundation-sdk/go/statetimeline"
	"github.com/grafana/grafana-foundation-sdk/go/timeseries"
)

const (
	// incusUID is grafana.com 19727's uid, which this dashboard replaces.
	// Provisioning keeps a removed dashboard (disableDeletion), so taking its
	// uid overwrites it in place and keeps bookmarks working.
	incusUID = "bGY-LSB7k"

	// A VM is its host, project and name: names repeat across projects and
	// hypervisors. Containers report the same series and are left out.
	vmKey     = "host, project, name"
	onHostVMs = `host=~"$host",type="virtual-machine"`
	onVM      = onHostVMs + `,name=~"$name"`

	// downLookback is how far back a down hypervisor's VMs are looked for,
	// whatever the dashboard's range: it reported none since it went down.
	// One down longer has no VMs listed.
	downLookback = "30d"

	// Whole disks only: partitions repeat their disk, loop and zram are not storage.
	vmDisks = `device=~"[sv]d[a-z]+|nvme[0-9]+n[0-9]+"`
	// Real filesystems only: tmpfs and the /run mounts are per-boot scratch.
	vmFilesystems = `fstype!="tmpfs",mountpoint!~"/run/.*"`

	// Physical and tunnel links only. Docker bridges and veths carry traffic the
	// main link also counts, and a host running containers has dozens of them.
	vmLinks = `device!~"lo|veth.*|docker.*|br-.*"`

	incusAlerts = `alertname=~"Incus.*|Hypervisor.*"`
)

func rate(metric, scope string, extra ...string) string {
	return "rate(" + sel(metric, scope, extra...) + "[$__rate_interval])"
}

// cpuRate drops per-vCPU rates above one second per second, which no vCPU can
// do. While a VM boots and its agent is away, Incus reports QEMU's vCPU thread
// time as "system", counted since QEMU started; the jump from the guest's
// counter to that one is not a reset, so rate() reads it as CPU time. Its size
// depends on how long QEMU ran first, so it can land just above 1, where scrape
// jitter on a pegged vCPU lands too. No cutoff tells them apart; dropping both
// costs a dip at saturation, where clamping would draw a pegged VM at boot.
func cpuRate(scope string, extra ...string) string {
	return "(" + rate("incus_cpu_seconds_total", scope, extra...) + " <= 1)"
}

// Running VMs are those with CPU series, which Incus exports without the agent.
var (
	vmCPUs    = sel("incus_cpu_seconds_total", onVM, `mode="user"`)
	hostDown  = `max by (host) (` + sel("up", onHost, `job="incus"`) + `) == 0`
	hostCores = `count by (host) (` + sel("node_cpu_seconds_total", onHost, `mode="idle"`) + `)`
	hostIdle  = `avg by (host) (` + rate("node_cpu_seconds_total", onHost, `mode="idle"`) + `)`
	hostTotal = `max by (host) (` + sel("node_memory_MemTotal_bytes", onHost) + `)`
	hostAvail = `max by (host) (` + sel("node_memory_MemAvailable_bytes", onHost) + `)`
	// zeroPerHost is 0 for every hypervisor that answers, so one without VMs
	// reads 0 and a down one stays blank, not falsely empty.
	zeroPerHost = `max by (host) (` + sel("up", onHost, `job="incus"`) + ` == 1) * 0`
)

// vcpu0 is one series per VM: the guest and QEMU both report vCPU 0, and a
// range lookup over every vCPU is far heavier.
func vcpu0(scope string) string {
	return sel("incus_cpu_seconds_total", scope, `mode="user"`, `cpu="0"`)
}

// downVMs is what each down hypervisor ran at its last good scrape. Only a
// good scrape writes the daemon's uptime, and a VM's series come in the same
// scrapes, so a VM it still ran shares that sample time; one stopped, deleted
// or moved away earlier has an older one. The step bounds how late before the
// outage a VM can start and still be listed, and hides a recovery shorter than
// itself; a finer one costs more.
func downVMs(scope string) string {
	lastSeen := func(expr string) string {
		return `last_over_time(timestamp(` + expr + `)[` + downLookback + `:5m])`
	}

	return `(` + lastSeen(vcpu0(scope)) + ` >= on (host) group_left () max by (host) (` + lastSeen(sel("incus_uptime_seconds", onHost)) + `) and on (host) ` + hostDown + `)`
}

// vmsSeen is every VM with CPU series in the range, and those a down
// hypervisor ran at its last scrape, so a VM that stopped or sits on a dead
// hypervisor is still accounted for however long ago it went. The VM
// variable lists the same set.
func vmsSeen(scope string) string {
	return `group by (` + vmKey + `) (last_over_time(` + vcpu0(scope) + `[$__range]) or ` + downVMs(scope) + `)`
}

// withAgent keeps VMs whose agent answers. Without it Incus falls back to
// QEMU and still exports the guest clock, as 0, and zeros for other
// agent-only series, so a present series proves nothing.
func withAgent(scope string) string {
	return sel("incus_time_seconds", scope) + ` > 0`
}

// agentOnly drops a VM's samples taken while its agent is away: Incus then
// reports host estimates under the guest's metric names.
func agentOnly(expr string) string {
	return `(` + expr + `) and on (` + vmKey + `) ` + withAgent(onVM)
}

// oomKills counts guest OOM kills over the range from agent samples only:
// the fallback reports the counter as 0, and increase() would read the
// agent's return as a reset followed by every kill since boot.
func oomKills(scope string) string {
	return `round(increase((` + sel("incus_memory_OOM_kills_total", scope) + ` and on (` + vmKey + `) ` + withAgent(scope) + `)[$__range:]))`
}

// besideLegend moves the legend right, where it lists four or more series
// without scrolling.
func besideLegend(p *timeseries.PanelBuilder) *timeseries.PanelBuilder {
	return p.Legend(legend("lastNotNull", "max").Placement(common.LegendPlacementRight))
}

// mirrored draws writes and transmits below the axis, so both directions share
// one scale without hiding each other.
func mirrored(p *timeseries.PanelBuilder) *timeseries.PanelBuilder {
	return p.OverrideByRegexp("^(write|tx)( .*)?$", []dashboard.DynamicConfigValue{{Id: "custom.transform", Value: "negative-Y"}})
}

// zeroIsGood colours a count that should be empty: green at zero, red from one.
func zeroIsGood() []dashboard.DynamicConfigValue { return colorBy(steps("green", at(1, "red"))) }

// showOnly opens this dashboard filtered to the clicked row; extra carries
// more of the row's identity as further variables.
func showOnly(variable, label, extra string) map[string]any {
	return map[string]any{
		"title": "Show only " + label + " ${__value.raw}",
		"url":   "/d/" + incusUID + "/incus?${__url_time_range}&${datasource:queryparam}" + extra + "&var-" + variable + "=${__value.raw}",
	}
}

func overviewPanels() []cog.Builder[dashboard.Panel] {
	running := `count(group by (` + vmKey + `) (` + sel("incus_cpu_seconds_total", onHostVMs) + `))`
	defined := `sum(` + sel("incus_project_resources_total", onHost, `resource="virtual-machines"`) + `)`

	return []cog.Builder[dashboard.Panel]{
		count("Hypervisors", "Incus daemons that answer the scrape, and those that do not. A down hypervisor stops reporting its VMs too, so everything below goes quiet for it.",
			promInstant(`sum(`+sel("up", onHost, `job="incus"`)+`)`, "up"),
			promInstant(`count(`+sel("up", onHost, `job="incus"`)+` == 0) or vector(0)`, "down")).
			OverrideByName("down", zeroIsGood()),
		count("VMs", "VMs running, which report CPU, and VMs not reporting: defined on a live hypervisor but without CPU series, plus those running on one when it went down. Incus has no state metric, so a VM not reporting is stopped, or running while its metrics fail.",
			promInstant(running+` or vector(0)`, "running"),
			promInstant(`(`+defined+` - (`+running+` or vector(0)) or vector(0)) + (count(`+downVMs(onHostVMs)+`) or vector(0))`, "not reporting")).
			OverrideByName("not reporting", colorBy(steps("text", at(1, "red")))),
		count("VMs without agent", "Running VMs whose guest clock reads zero or nothing, which only the incus-agent sets. Without it, Incus falls back to QEMU's own figures: CPU stays, memory, disk and network are host estimates, and filesystems and processes are empty.",
			promInstant(`count(group by (`+vmKey+`) (`+sel("incus_cpu_seconds_total", onHostVMs)+`) unless on (`+vmKey+`) `+withAgent(onHostVMs)+`) or vector(0)`, "no agent")).
			OverrideByName("no agent", zeroIsGood()),
		count("OOM kills", "Out-of-memory kills inside guests over the dashboard's time range, counted while the agent reports. Any kill means a VM needs more memory or has a leak; the VMs table says which. Incus does not fill this for Linux VMs, so 0 proves nothing; the OOMKill alert and Node Exporter Full read the guest itself.",
			promInstant(`sum(`+oomKills(onHostVMs)+`) or vector(0)`, "kills")).
			OverrideByName("kills", zeroIsGood()),
		count("Warnings", "Warnings the Incus daemons hold now. They stay until deleted, so a standing count is old news; check incus warning list and delete what is handled.",
			promInstant(`sum(`+sel("incus_warnings_total", onHost)+`) or vector(0)`, "warnings")).
			OverrideByName("warnings", colorBy(steps("green", at(1, "orange")))),
		count("Firing alerts", "Incus and hypervisor alert rules firing now, fleet-wide whatever hosts are selected. Counted in Prometheus, before Alertmanager's silences and inhibit rules, so a down hypervisor also counts its guests' alerts, which do not page. The Fleet dashboard's Alerts table shows what pages.",
			promInstant(`count(ALERTS{alertstate="firing",`+incusAlerts+`}) or vector(0)`, "firing")).
			OverrideByName("firing", zeroIsGood()),
		grid("Hypervisors", "One row per hypervisor, down ones first; a down daemon keeps its row with the rest blank. Overcommit is what guests were given over what the host has; above 1 is fine for CPU and risky for memory. Pool is the fullest storage pool. A cell is coloured only when it needs a look. Click a host to filter this dashboard to it or open it in Node Exporter Full.",
			cell{"Daemon", `max by (host) (` + sel("up", onHost, `job="incus"`) + `)`, mapped(states(map[string]string{"1": "up:text", "0": "down:red"}))},
			cell{"CPU", `100 * (1 - ` + hostIdle + `)`, percentCell()},
			cell{"Memory", `100 * (1 - ` + hostAvail + ` / ` + hostTotal + `)`, percentCell()},
			cell{"vCPU overcommit", `count by (host) (` + sel("incus_cpu_seconds_total", onHostVMs, `mode="user"`) + `) / ` + hostCores, []dashboard.DynamicConfigValue{unit("suffix:×"), {Id: "decimals", Value: 2}}},
			cell{"Memory overcommit", `sum by (host) (` + sel("incus_memory_MemTotal_bytes", onHost) + `) / ` + hostTotal, append([]dashboard.DynamicConfigValue{unit("suffix:×"), {Id: "decimals", Value: 2}}, textColored(steps("text", at(1, "orange")))...)},
			cell{"Pool", `100 * max by (host) (` + sel("incus_storage_pool_used_bytes", onHost) + ` / ` + sel("incus_storage_pool_size_bytes", onHost) + `)`, percentCell()},
			cell{"ZFS pools", `count by (host) (` + sel("node_zfs_zpool_state", onHost, `state!="online"`) + ` == 1) or on (host) max by (host) (` + sel("node_zfs_zpool_state", onHost) + `) * 0`, append(textColored(redFromOne()), dashboard.DynamicConfigValue{Id: "mappings", Value: []dashboard.ValueMapping{states(map[string]string{"0": "online:text"})}})},
			cell{"VMs", `count by (host) (group by (` + vmKey + `) (` + sel("incus_cpu_seconds_total", onHostVMs) + `)) or on (host) ` + zeroPerHost, nil},
			cell{"Daemon uptime", `max by (host) (` + sel("incus_uptime_seconds", onHost) + `)`, []dashboard.DynamicConfigValue{unit("s")}},
			cell{"exporter", exporterOf(onHost), hidden()},
		).
			// Sized for a handful of hypervisors; more scroll.
			Height(6).
			OverrideByName("host", keyColumn("Hypervisor", showOnly("host", "hypervisor", ""), nodeExporterFull())).
			OverrideByName("job", hidden()).
			OverrideByName("instance", hidden()).
			SortBy(sortedBy("Daemon", false, "Hypervisor")),
	}
}

func hypervisorPanels() []cog.Builder[dashboard.Panel] {
	return []cog.Builder[dashboard.Panel]{
		chart("CPU", "Host CPU busy, and the share of host cores guests keep busy. A gap between them is the host's own work, ZFS mostly.", "percent", 12,
			prom(`100 * (1 - `+hostIdle+`)`, "host busy"),
			prom(`100 * sum by (host) (`+cpuRate(onHost, `mode!~"idle|steal"`)+`) / `+hostCores, "guests")).
			Min(0).Max(100),
		besideLegend(chart("Memory", "Host memory used against what guests were given and what they use. Guest memory above host total is overcommit; it holds only while guests leave theirs unused. Guests used leaves out VMs without their agent, whose use Incus can only estimate.", "bytes", 12,
			prom(hostTotal, "host total"),
			prom(hostTotal+` - `+hostAvail, "host used"),
			prom(`sum by (host) (`+sel("incus_memory_MemTotal_bytes", onHost)+`)`, "guests given"),
			prom(`sum by (host) ((`+sel("incus_memory_MemTotal_bytes", onHost)+` - `+sel("incus_memory_MemAvailable_bytes", onHost)+`) and on (`+vmKey+`) `+withAgent(onHost)+`)`, "guests used"))),
		chart("Storage pools", "Used share of each Incus storage pool. VM disks and snapshots live here; a full pool stops writes in every guest on it.", "percent", 8,
			prom(`100 * `+sel("incus_storage_pool_used_bytes", onHost)+` / `+sel("incus_storage_pool_size_bytes", onHost), "{{pool}}")).
			Min(0).Max(100).Decimals(1),
		chart("Daemon uptime", "Time since the Incus daemon started. A drop to zero is a restart, also marked as an annotation.", "s", 8,
			prom(sel("incus_uptime_seconds", onHost), "uptime")),
		chart("Warnings and operations", "Warnings the daemon holds and operations in flight. Both are gauges. Operations that never return to zero are stuck.", "none", 8,
			prom(sel("incus_warnings_total", onHost), "warnings"),
			prom(sel("incus_operations_total", onHost), "operations")),
		chart("Goroutines", "Goroutines in the Incus daemon. Steady growth without load is a leak.", "none", 8,
			prom(sel("incus_go_goroutines", onHost), "goroutines")).
			// From zero, so normal jitter reads as flat and a leak as a climb.
			Min(0),
		chart("Daemon heap", "Live heap of the Incus daemon and what it holds from the OS. Steady growth is a leak.", "bytes", 8,
			prom(sel("incus_go_heap_alloc_bytes", onHost), "live"),
			prom(sel("incus_go_heap_sys_bytes", onHost), "from OS")).
			Min(0),
		chart("Scrape duration", "How long Prometheus takes to collect Incus metrics. The daemon asks every agent, so a slow or hung guest shows up here first.", "s", 8,
			prom(sel("scrape_duration_seconds", onHost, `job="incus"`), "scrape")),
	}
}

func vmsPanels() []cog.Builder[dashboard.Panel] {
	byVM := func(metric string, extra ...string) string {
		return `max by (` + vmKey + `) (` + sel(metric, onVM, extra...) + `)`
	}
	vcpus := `count by (` + vmKey + `) (` + vmCPUs + `)`
	// Boot time reads 0 while a VM starts, which would count each reboot twice.
	booted := sel("incus_boot_time_seconds", onVM) + ` > 0`

	running := `group by (` + vmKey + `) (` + vmCPUs + `)`
	// 2 running with agent, 1 running without, -1 running on its hypervisor
	// when that went down, 0 otherwise not reporting.
	presence := running + ` + (group by (` + vmKey + `) (` + withAgent(onVM) + `) or ` + running + ` * 0)`
	state := presence +
		` or on (` + vmKey + `) group by (` + vmKey + `) (` + downVMs(onVM) + `) * 0 - 1` +
		` or on (` + vmKey + `) group by (` + vmKey + `) (last_over_time(` + vcpu0(onVM) + `[$__range])) * 0`

	return []cog.Builder[dashboard.Panel]{
		grid("VMs", "One row per VM seen in the range, or running on a hypervisor when it went down, problems first. State is running, running without agent (memory is then blank, disk and network are host estimates), not reporting (stopped, deleted or moved away, or failing to report while its hypervisor answers), or hypervisor down (it ran there at the last scrape). CPU excludes steal, which is time the host did not give. Reboots and OOM kills count over the dashboard's range; Incus does not fill OOM kills for Linux VMs, so 0 there proves nothing. A cell is coloured only when it needs a look. Click a VM to show only it and its hypervisor; a VM of the same name in another project there shows too.",
			cell{"State", state, mapped(states(map[string]string{"2": "running:text", "1": "no agent:orange", "0": "not reporting:orange", "-1": "hypervisor down:red"}))},
			cell{"vCPUs", vcpus, nil},
			cell{"CPU", `100 * sum by (` + vmKey + `) (` + cpuRate(onVM, `mode!~"idle|steal"`) + `) / ` + vcpus, percentCell()},
			cell{"Steal", `100 * sum by (` + vmKey + `) (` + cpuRate(onVM, `mode="steal"`) + `) / ` + vcpus, append([]dashboard.DynamicConfigValue{unit("percent"), {Id: "decimals", Value: 1}}, textColored(steps("text", at(5, "orange"), at(20, "red")))...)},
			cell{"Memory", `100 * (1 - ` + byVM("incus_memory_MemAvailable_bytes") + ` / ` + byVM("incus_memory_MemTotal_bytes") + `) and on (` + vmKey + `) ` + withAgent(onVM), percentCell()},
			cell{"Root filesystem", `100 * (1 - ` + byVM("incus_filesystem_avail_bytes", `mountpoint="/"`) + ` / ` + byVM("incus_filesystem_size_bytes", `mountpoint="/"`) + `)`, percentCell()},
			cell{"Uptime", `time() - max by (` + vmKey + `) (` + booted + `)`, []dashboard.DynamicConfigValue{unit("s")}},
			cell{"Reboots", `max by (` + vmKey + `) (changes((` + booted + `)[$__range:]))`, textColored(steps("text", at(1, "orange")))},
			// Counts over the range are history, true even for a VM now gone, so
			// they stay; plain at zero, since zero proves nothing about a VM
			// that stopped reporting.
			cell{"OOM kills", `max by (` + vmKey + `) (` + oomKills(onVM) + `)`, textColored(redFromOne())},
		).
			Height(11).
			OverrideByName("host", []dashboard.DynamicConfigValue{{Id: "displayName", Value: "Hypervisor"}}).
			OverrideByName("project", []dashboard.DynamicConfigValue{{Id: "displayName", Value: "Project"}}).
			// No project variable: same-named VMs in two projects of one
			// hypervisor still show together.
			OverrideByName("name", keyColumn("VM", showOnly("name", "VM", "&var-host=${__data.fields.host}"))).
			SortBy(sortedBy("State", false, "VM")),
		statetimeline.NewPanelBuilder().
			Title("VM presence").
			Description("When each VM reported. Green runs with its agent, yellow runs without it, a gap is a VM that was stopped, gone, failing to report or on a dead hypervisor.").
			Datasource(promDS()).
			Span(24).Height(8).
			Legend(simpleLegend()).
			ShowValue(common.VisibilityModeNever).
			Mappings([]dashboard.ValueMapping{states(map[string]string{"1": "no agent:yellow", "2": "running:green"})}).
			WithTarget(prom(presence, "{{name}} ({{host}}/{{project}})").RefId("A")),
	}
}

func vmPanels() []cog.Builder[dashboard.Panel] {
	return []cog.Builder[dashboard.Panel]{
		// irq, softirq and nice are slivers; apart they only crowd the legend.
		besideLegend(stacked(chart("CPU by mode", "Share of the VM's vCPUs per mode. Steal is time the host did not give; iowait is time waiting on disk; other is interrupts and niced work.", "percent", 12,
			prom(`100 * sum by (host, project, mode) (`+cpuRate(onVM, `mode=~"user|system|iowait|steal"`)+`) / on (host, project) group_left () count by (host, project) (`+vmCPUs+`)`, "{{mode}}"),
			prom(`100 * sum by (host, project) (`+cpuRate(onVM, `mode=~"irq|softirq|nice"`)+`) / count by (host, project) (`+vmCPUs+`)`, "other")))),
		besideLegend(chart("Memory", "Guest memory as the agent reports it, blank while it is away. Used is total minus available, as the alerts compute it; cache is reclaimable. Any swap means the VM ran short, but Incus reports only cached swap for Linux VMs, less than is used; Node Exporter Full has the true figure.", "bytes", 12,
			prom(agentOnly(sel("incus_memory_MemTotal_bytes", onVM)), "total"),
			prom(agentOnly(sel("incus_memory_MemTotal_bytes", onVM)+` - `+sel("incus_memory_MemAvailable_bytes", onVM)), "used"),
			prom(agentOnly(sel("incus_memory_Cached_bytes", onVM)), "cache"),
			prom(agentOnly(sel("incus_memory_Swap_bytes", onVM)), "swap"))),
		chart("Filesystems", "Used share of each real filesystem in the guest.", "percent", 12,
			prom(`100 * (1 - `+sel("incus_filesystem_avail_bytes", onVM, vmFilesystems)+` / `+sel("incus_filesystem_size_bytes", onVM, vmFilesystems)+`)`, "{{mountpoint}}")).
			Min(0).Max(100),
		chart("Processes", "Processes in the guest. Steady growth is a leak of workers or zombies.", "none", 12,
			prom(sel("incus_procs_total", onVM), "processes")),
		mirrored(chart("Disk throughput", "Bytes per second per disk: reads up, writes down.", "Bps", 12,
			prom(rate("incus_disk_read_bytes_total", onVM, vmDisks), "read {{device}}"),
			prom(rate("incus_disk_written_bytes_total", onVM, vmDisks), "write {{device}}"))),
		mirrored(chart("Disk IOPS", "Completed operations per second per disk: reads up, writes down.", "iops", 12,
			prom(rate("incus_disk_reads_completed_total", onVM, vmDisks), "read {{device}}"),
			prom(rate("incus_disk_writes_completed_total", onVM, vmDisks), "write {{device}}"))),
		besideLegend(mirrored(chart("Network", "Bits per second per interface: received up, sent down. Container bridges and veths are left out; their traffic also crosses the main interface.", "bps", 12,
			prom(rate("incus_network_receive_bytes_total", onVM, vmLinks)+` * 8`, "rx {{device}}"),
			prom(rate("incus_network_transmit_bytes_total", onVM, vmLinks)+` * 8`, "tx {{device}}")))),
		mirrored(chart("Packets", "Packets per second over all interfaces but container plumbing: received up, sent down.", "pps", 6,
			prom(`sum by (host, project) (`+rate("incus_network_receive_packets_total", onVM, vmLinks)+`)`, "rx"),
			prom(`sum by (host, project) (`+rate("incus_network_transmit_packets_total", onVM, vmLinks)+`)`, "tx"))),
		chart("Errors and drops", "Interface errors and drops per second over all interfaces but container plumbing. Anything but zero is worth a look; errors also raise an alert. Incus does not fill these for Linux VMs, so a flat 0 proves nothing; Node Exporter Full has the guest's own.", "pps", 6,
			prom(`sum by (host, project) (`+rate("incus_network_receive_errs_total", onVM, vmLinks)+`)`, "rx errors"),
			prom(`sum by (host, project) (`+rate("incus_network_transmit_errs_total", onVM, vmLinks)+`)`, "tx errors"),
			prom(`sum by (host, project) (`+rate("incus_network_receive_drop_total", onVM, vmLinks)+`)`, "rx drops"),
			prom(`sum by (host, project) (`+rate("incus_network_transmit_drop_total", onVM, vmLinks)+`)`, "tx drops")).
			// Zero is the normal case; without a floor the axis invents a scale.
			Min(0).AxisSoftMax(10).
			// Four all-zero rows of calcs say nothing; names in a line fit.
			Legend(simpleLegend()),
	}
}

// buildIncus assembles the Incus dashboard: the fleet of hypervisors and the VMs
// they run. Host hardware stays in Node Exporter Full, which each hypervisor links to.
//
//nolint:staticcheck // v1 model required for portable file-based provisioning
func buildIncus() (dashboard.Dashboard, error) {
	b := dashboard.NewDashboardBuilder("Incus").
		Uid(incusUID).
		Description("Incus hypervisors and the VMs they run. Generated from pkgs/dashboards.").
		Tags([]string{"incus", "nix", "generated"}).
		Refresh("1m").
		Time("now-6h", "now").
		WithVariable(promVariable()).
		// Driven by up, so a hypervisor whose daemon is down stays selectable.
		WithVariable(pickMany("host", "Hypervisor", `label_values(up{job="incus"}, host)`)).
		// The VMs table's set, so a down hypervisor's VMs stay selectable.
		WithVariable(pickMany("name", "VM", `query_result(group by (name) (`+vmsSeen(onHostVMs)+`))`).Regex(`/name="([^"]+)"/`)).
		// Both off by default: annotations cannot follow a repeated row, so
		// every row would carry every host's and VM's events. Daemon uptime,
		// Reboots and VM presence already show them; the toggles are for a
		// single host or VM.
		Annotation(dashboard.NewAnnotationQueryBuilder().
			Name("VM boots").
			Datasource(promDS()).
			Enable(false).
			IconColor("blue").
			Step("1m").
			Expr(`time() - ` + sel("incus_boot_time_seconds", onVM) + ` < 300`).
			TitleFormat("{{name}} booted")).
		Annotation(dashboard.NewAnnotationQueryBuilder().
			Name("Daemon restarts").
			Datasource(promDS()).
			Enable(false).
			IconColor("orange").
			Step("1m").
			Expr(sel("incus_uptime_seconds", onHost) + ` < 300`).
			TitleFormat("Incus restarted on {{host}}"))

	return withRows(b, []row{
		{"Fleet", false, "", overviewPanels()},
		{"Hypervisor $host", true, "host", hypervisorPanels()},
		{"VMs", false, "", vmsPanels()},
		{"VM $name", true, "name", vmPanels()},
	}).Build()
}
