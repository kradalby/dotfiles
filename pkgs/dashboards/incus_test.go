package main

import (
	"encoding/json"
	"regexp"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

// incusMetrics is every incus_* name the fleet's Incus exports. Incus is
// upstream, so there is no local source to check panels against; a renamed or
// typo'd metric would otherwise leave a panel silently empty.
var incusMetrics = map[string]bool{
	"incus_boot_time_seconds":              true,
	"incus_cpu_effective_total":            true,
	"incus_cpu_seconds_total":              true,
	"incus_disk_read_bytes_total":          true,
	"incus_disk_reads_completed_total":     true,
	"incus_disk_writes_completed_total":    true,
	"incus_disk_written_bytes_total":       true,
	"incus_filesystem_avail_bytes":         true,
	"incus_filesystem_free_bytes":          true,
	"incus_filesystem_size_bytes":          true,
	"incus_go_alloc_bytes":                 true,
	"incus_go_alloc_bytes_total":           true,
	"incus_go_buck_hash_sys_bytes":         true,
	"incus_go_frees_total":                 true,
	"incus_go_gc_sys_bytes":                true,
	"incus_go_goroutines":                  true,
	"incus_go_heap_alloc_bytes":            true,
	"incus_go_heap_idle_bytes":             true,
	"incus_go_heap_inuse_bytes":            true,
	"incus_go_heap_objects":                true,
	"incus_go_heap_released_bytes":         true,
	"incus_go_heap_sys_bytes":              true,
	"incus_go_lookups_total":               true,
	"incus_go_mallocs_total":               true,
	"incus_go_mcache_inuse_bytes":          true,
	"incus_go_mcache_sys_bytes":            true,
	"incus_go_mspan_inuse_bytes":           true,
	"incus_go_mspan_sys_bytes":             true,
	"incus_go_next_gc_bytes":               true,
	"incus_go_other_sys_bytes":             true,
	"incus_go_stack_inuse_bytes":           true,
	"incus_go_stack_sys_bytes":             true,
	"incus_go_sys_bytes":                   true,
	"incus_memory_Active_anon_bytes":       true,
	"incus_memory_Active_bytes":            true,
	"incus_memory_Active_file_bytes":       true,
	"incus_memory_Cached_bytes":            true,
	"incus_memory_Dirty_bytes":             true,
	"incus_memory_HugepagesFree_bytes":     true,
	"incus_memory_HugepagesTotal_bytes":    true,
	"incus_memory_Inactive_anon_bytes":     true,
	"incus_memory_Inactive_bytes":          true,
	"incus_memory_Inactive_file_bytes":     true,
	"incus_memory_Mapped_bytes":            true,
	"incus_memory_MemAvailable_bytes":      true,
	"incus_memory_MemFree_bytes":           true,
	"incus_memory_MemTotal_bytes":          true,
	"incus_memory_OOM_kills_total":         true,
	"incus_memory_RSS_bytes":               true,
	"incus_memory_Shmem_bytes":             true,
	"incus_memory_Swap_bytes":              true,
	"incus_memory_Unevictable_bytes":       true,
	"incus_memory_Writeback_bytes":         true,
	"incus_network_receive_bytes_total":    true,
	"incus_network_receive_drop_total":     true,
	"incus_network_receive_errs_total":     true,
	"incus_network_receive_packets_total":  true,
	"incus_network_transmit_bytes_total":   true,
	"incus_network_transmit_drop_total":    true,
	"incus_network_transmit_errs_total":    true,
	"incus_network_transmit_packets_total": true,
	"incus_operations_total":               true,
	"incus_procs_total":                    true,
	"incus_project_resources_total":        true,
	"incus_storage_pool_size_bytes":        true,
	"incus_storage_pool_used_bytes":        true,
	"incus_time_seconds":                   true,
	"incus_uptime_seconds":                 true,
	"incus_warnings_total":                 true,
}

func incusJSON(t *testing.T) string {
	t.Helper()

	raw, err := json.Marshal(dashboardModel(t, buildIncus))
	require.NoError(t, err)

	return string(raw)
}

// exprs lists every PromQL query: panel targets, variables and annotations.
func exprs(t *testing.T) []string {
	t.Helper()

	var out []string

	for _, p := range dashboardPanels(t, buildIncus) {
		targets, _ := p["targets"].([]any)
		for _, target := range targets {
			out = append(out, target.(map[string]any)["expr"].(string))
		}
	}

	m := dashboardModel(t, buildIncus)
	for _, a := range m["annotations"].(map[string]any)["list"].([]any) {
		out = append(out, a.(map[string]any)["expr"].(string))
	}

	for _, v := range m["templating"].(map[string]any)["list"].([]any) {
		if q, ok := v.(map[string]any)["query"].(string); ok && v.(map[string]any)["type"] == "query" {
			out = append(out, q)
		}
	}

	return out
}

func TestIncusIdentity(t *testing.T) {
	m := dashboardModel(t, buildIncus)
	require.Equal(t, incusUID, m["uid"])
	require.Contains(t, m["tags"], "generated")

	vars := map[string]bool{}
	for _, v := range m["templating"].(map[string]any)["list"].([]any) {
		vars[v.(map[string]any)["name"].(string)] = true
	}

	require.Equal(t, map[string]bool{"datasource": true, "host": true, "name": true}, vars)
}

func TestIncusQueriesUseOnlyExportedMetrics(t *testing.T) {
	pattern := regexp.MustCompile(`incus_[A-Za-z0-9_]+`)
	seen := 0

	for _, expr := range exprs(t) {
		for _, name := range pattern.FindAllString(expr, -1) {
			seen++

			require.True(t, incusMetrics[name], "%q queries %s, which Incus does not export", expr, name)
		}
	}

	require.Positive(t, seen)
}

// Every query must go through the datasource variable, or the panel breaks when
// the datasource is picked by uid at provisioning.
func TestIncusPanelsUseTheDatasourceVariable(t *testing.T) {
	for _, p := range dashboardPanels(t, buildIncus) {
		require.Equal(t, "${datasource}", p["datasource"].(map[string]any)["uid"], p["title"])
	}
}

// These count what is there now. rate() of a gauge reads every drop as a reset.
func TestIncusGaugesAreNotRated(t *testing.T) {
	for _, expr := range exprs(t) {
		for _, gauge := range []string{"incus_operations_total", "incus_warnings_total"} {
			require.NotRegexp(t, `(rate|increase|irate)\(`+gauge, expr)
		}
	}
}

// IncusOS ships node_* in the incus job and NixOS hypervisors in nodes, so a
// job matcher would blank one of them.
func TestIncusHostSeriesJoinOnHostNotJob(t *testing.T) {
	for _, expr := range exprs(t) {
		if strings.Contains(expr, "node_") {
			require.NotContains(t, expr, "job=", expr)
		}
	}
}

// incus_cpu_effective_total reads 0 for VMs, so counting vCPUs from it shows none.
func TestIncusVCPUsComeFromCPUSeries(t *testing.T) {
	require.NotContains(t, incusJSON(t), "incus_cpu_effective_total")
}

// Loopback is not traffic, and container bridges and veths repeat what the main
// link carries while adding dozens of series on a docker host.
func TestIncusNetworkPanelsSkipLoopbackAndContainerPlumbing(t *testing.T) {
	seen := 0

	for _, expr := range exprs(t) {
		if strings.Contains(expr, "incus_network_") {
			seen++

			require.Contains(t, expr, vmLinks)
		}

		if strings.Contains(expr, "_packets_total") {
			require.NotContains(t, expr, "* 8", "packets are not bits")
		}
	}

	require.Positive(t, seen)
}

// While a VM's agent is away Incus reports QEMU's vCPU thread time instead of
// the guest's counters; the switch reads as a jump of days. Every CPU rate must
// drop rates no vCPU can reach.
func TestIncusCPURatesDropImpossibleSpikes(t *testing.T) {
	seen := 0

	for _, expr := range exprs(t) {
		for _, part := range strings.Split(expr, "rate(incus_cpu_seconds_total")[1:] {
			seen++

			_, after, ok := strings.Cut(part, "[$__rate_interval])")
			require.True(t, ok, expr)
			require.True(t, strings.HasPrefix(after, " <= 1)"), "unguarded CPU rate in %q", expr)
		}
	}

	require.Positive(t, seen)
}

// incus_time_seconds is read from a metrics cache, so its distance from the
// scrape time is the cache's age, the same for every VM on a host, not skew.
func TestIncusShowsNoFakeClockSkew(t *testing.T) {
	require.NotContains(t, incusJSON(t), "timestamp(incus_time_seconds")
}

// The VMs table keys its rows on VMs seen in the range, as the VM variable and
// presence timeline do, so a VM on a dead hypervisor keeps a row that says so.
func TestIncusVMRowsComeFromTheRange(t *testing.T) {
	for _, p := range dashboardPanels(t, buildIncus) {
		if p["type"] != "table" || p["title"] != "VMs" {
			continue
		}

		first := p["targets"].([]any)[0].(map[string]any)["expr"].(string)
		require.Contains(t, first, "last_over_time(incus_cpu_seconds_total")
		// One series per VM: a range lookup over every vCPU is far heavier.
		require.Contains(t, first, `mode="user",cpu="0"}[$__range]`)
		require.Contains(t, first, `up{host=~"$host",job="incus"}`)

		return
	}

	t.Fatal("panel not found")
}

func TestIncusRowsFollowThePlan(t *testing.T) {
	type header struct {
		Title     string
		Collapsed bool
		Repeat    string
	}

	var rows []header

	for _, item := range dashboardModel(t, buildIncus)["panels"].([]any) {
		p := item.(map[string]any)
		if p["type"] == "row" {
			repeat, _ := p["repeat"].(string)
			rows = append(rows, header{p["title"].(string), p["collapsed"] == true, repeat})
		}
	}

	require.Equal(t, []header{
		{"Fleet", false, ""},
		{"Hypervisor $host", true, "host"},
		{"VMs", false, ""},
		{"VM $name", true, "name"},
	}, rows)
}

// A hypervisor whose daemon is down has no incus_* series. Rows keyed on up
// keep it in the table as down instead of dropping it.
func TestIncusFleetTableKeepsDownHypervisors(t *testing.T) {
	for _, p := range dashboardPanels(t, buildIncus) {
		if p["type"] != "table" || p["title"] != "Hypervisors" {
			continue
		}

		first := p["targets"].([]any)[0].(map[string]any)["expr"].(string)
		require.Contains(t, first, `up{`)

		return
	}

	t.Fatal("panel not found")
}

func TestIncusTablesLinkDown(t *testing.T) {
	raw := incusJSON(t)
	require.Contains(t, raw, "var-host=${__value.raw}")
	// A VM's name repeats across hypervisors, so its link carries its host.
	require.Contains(t, raw, "\\u0026var-host=${__data.fields.host}\\u0026var-name=${__value.raw}")
	// Per host, so Node Exporter Full opens on the clicked one, not its default.
	require.Contains(t, raw, "/d/"+nodeExporterFullUID+"?${__url_time_range}\\u0026var-job=${__data.fields.job}\\u0026var-node=${__data.fields.instance}")
}

// incusFleet is three hypervisors at 240m with a one-hour range. h1 answers.
// On it, a runs with its agent and lost it for ten minutes; a second a in
// project p2 never had one; b is OOM-killed once; c stopped long before the
// range and d within it; k is a container. h2 went down at 150m, longer ago
// than the range, with e, its own a, and l, started at 140m; g was deleted
// from it at 100m and m migrated from it to h1 at 90m. h3 went down at 150m
// too, empty since x stopped at 50m.
var incusFleet = []promSeries{
	{`up{job="incus",host="h1"}`, "1x241"},
	{`up{job="incus",host="h2"}`, "1x150 0x90"},
	{`up{job="incus",host="h3"}`, "1x150 0x90"},
	{`incus_uptime_seconds{job="incus",host="h1"}`, "0+60x241"},
	{`incus_uptime_seconds{job="incus",host="h2"}`, "0+60x150"},
	{`incus_uptime_seconds{job="incus",host="h3"}`, "0+60x150"},
	{`incus_project_resources_total{host="h1",project="default",resource="virtual-machines"}`, "4x90 5x150"},
	{`incus_project_resources_total{host="h1",project="p2",resource="virtual-machines"}`, "1x241"},
	{`incus_project_resources_total{host="h2",project="default",resource="virtual-machines"}`, "2x140 3x10"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="a",type="virtual-machine",cpu="0",mode="user"}`, "0+30x241"},
	{`incus_cpu_seconds_total{host="h1",project="p2",name="a",type="virtual-machine",cpu="0",mode="user"}`, "0+30x241"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="b",type="virtual-machine",cpu="0",mode="user"}`, "0+30x241"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="c",type="virtual-machine",cpu="0",mode="user"}`, "0+30x100"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="d",type="virtual-machine",cpu="0",mode="user"}`, "0+30x220"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="k",type="container",cpu="0",mode="user"}`, "0+30x241"},
	{`incus_cpu_seconds_total{host="h2",project="default",name="e",type="virtual-machine",cpu="0",mode="user"}`, "0+30x150"},
	{`incus_cpu_seconds_total{host="h2",project="default",name="a",type="virtual-machine",cpu="0",mode="user"}`, "0+30x150"},
	{`incus_cpu_seconds_total{host="h2",project="default",name="g",type="virtual-machine",cpu="0",mode="user"}`, "0+30x100"},
	{`incus_cpu_seconds_total{host="h2",project="default",name="m",type="virtual-machine",cpu="0",mode="user"}`, "0+30x90"},
	{`incus_cpu_seconds_total{host="h1",project="default",name="m",type="virtual-machine",cpu="0",mode="user"}`, "_x90 0+30x150"},
	{`incus_cpu_seconds_total{host="h2",project="default",name="l",type="virtual-machine",cpu="0",mode="user"}`, "_x140 0+30x10"},
	{`incus_cpu_seconds_total{host="h3",project="default",name="x",type="virtual-machine",cpu="0",mode="user"}`, "0+30x50"},
	{`incus_time_seconds{host="h1",project="default",name="a",type="virtual-machine"}`, "1000+60x189 0x10 20000+60x40"},
	{`incus_time_seconds{host="h1",project="p2",name="a",type="virtual-machine"}`, "0x241"},
	{`incus_time_seconds{host="h1",project="default",name="b",type="virtual-machine"}`, "1000+60x241"},
	{`incus_time_seconds{host="h1",project="default",name="k",type="container"}`, "1000+60x241"},
	{`incus_time_seconds{host="h2",project="default",name="e",type="virtual-machine"}`, "1000+60x150"},
	{`incus_time_seconds{host="h2",project="default",name="a",type="virtual-machine"}`, "1000+60x150"},
	{`incus_time_seconds{host="h1",project="default",name="m",type="virtual-machine"}`, "_x90 1000+60x150"},
	{`incus_memory_OOM_kills_total{host="h1",project="default",name="a",type="virtual-machine"}`, "3x189 0x10 3x40"},
	{`incus_memory_OOM_kills_total{host="h1",project="default",name="b",type="virtual-machine"}`, "0x209 1x31"},
	{`incus_memory_MemTotal_bytes{host="h1",project="default",name="b",type="virtual-machine"}`, "100x241"},
	{`incus_memory_MemAvailable_bytes{host="h1",project="default",name="b",type="virtual-machine"}`, "25x241"},
	{`incus_memory_MemTotal_bytes{host="h1",project="p2",name="a",type="virtual-machine"}`, "100x241"},
	{`incus_memory_MemAvailable_bytes{host="h1",project="p2",name="a",type="virtual-machine"}`, "3x241"},
}

// The overview counts VMs by host, project and name, never containers, keeps
// a down hypervisor's VMs however long it has been down but not those gone
// from it before, whatever the range, and holds when the VM picker narrows. A
// guest clock of 0 is no agent.
func TestIncusOverviewCountsWhatIsThere(t *testing.T) {
	vms := func(q string) string { return target(t, buildIncus, "stat", "VMs", q) }
	oneVM := map[string]string{"$name": "b"}
	// From 60m: g and m still ran on h2 then.
	longRange := map[string]string{"$__range": "3h"}

	evalPromQL(t, incusFleet,
		promCase{expr: vms("A"), at: "240m", want: map[string]float64{"{}": 4}},
		promCase{expr: vms("B"), at: "240m", want: map[string]float64{"{}": 5}},
		promCase{expr: vms("B"), vars: oneVM, at: "240m", want: map[string]float64{"{}": 5}},
		promCase{expr: vms("B"), vars: longRange, at: "240m", want: map[string]float64{"{}": 5}},
		promCase{expr: target(t, buildIncus, "stat", "VMs without agent", "A"), at: "240m", want: map[string]float64{"{}": 1}},
		promCase{expr: target(t, buildIncus, "stat", "OOM kills", "A"), at: "240m", want: map[string]float64{"{}": 1}},
	)
}

func TestIncusVMTableKeysAndStates(t *testing.T) {
	vm := func(host, project, name string) string {
		return `{host="` + host + `", name="` + name + `", project="` + project + `"}`
	}

	evalPromQL(t, incusFleet,
		promCase{expr: target(t, buildIncus, "table", "VMs", "State"), at: "240m", want: map[string]float64{
			vm("h1", "default", "a"): 2,
			vm("h1", "p2", "a"):      1,
			vm("h1", "default", "b"): 2,
			vm("h1", "default", "d"): 0,
			vm("h1", "default", "m"): 2,
			vm("h2", "default", "a"): -1,
			vm("h2", "default", "e"): -1,
			vm("h2", "default", "l"): -1,
		}},
		// Gone from h2 before it went down: listed from the range, not down.
		promCase{expr: target(t, buildIncus, "table", "VMs", "State"), vars: map[string]string{"$__range": "3h"}, at: "240m", want: map[string]float64{
			vm("h1", "default", "a"): 2,
			vm("h1", "p2", "a"):      1,
			vm("h1", "default", "b"): 2,
			vm("h1", "default", "c"): 0,
			vm("h1", "default", "d"): 0,
			vm("h1", "default", "m"): 2,
			vm("h2", "default", "a"): -1,
			vm("h2", "default", "e"): -1,
			vm("h2", "default", "l"): -1,
			vm("h2", "default", "g"): 0,
			vm("h2", "default", "m"): 0,
		}},
		promCase{expr: target(t, buildIncus, "table", "VMs", "OOM kills"), at: "240m", want: map[string]float64{
			vm("h1", "default", "a"): 0,
			vm("h1", "default", "b"): 1,
		}},
		// Without its agent a VM's memory is the host's estimate: blank.
		promCase{expr: target(t, buildIncus, "table", "VMs", "Memory"), at: "240m", want: map[string]float64{
			vm("h1", "default", "b"): 75,
		}},
	)
}

// The VM row repeats on name alone, so VMs sharing a name on different
// hypervisors or projects share it; each must keep its own series.
func TestIncusVMRowKeepsSameNamedVMsApart(t *testing.T) {
	var cpu string

	for _, item := range dashboardModel(t, buildIncus)["panels"].([]any) {
		if r := item.(map[string]any); r["repeat"] == "name" {
			for _, p := range r["panels"].([]any) {
				if p := p.(map[string]any); p["title"] == "CPU by mode" {
					cpu = p["targets"].([]any)[0].(map[string]any)["expr"].(string)
				}
			}
		}
	}

	require.NotEmpty(t, cpu)
	evalPromQL(t, incusFleet, promCase{expr: cpu, vars: map[string]string{"$name": "a"}, at: "120m", want: map[string]float64{
		`{host="h1", mode="user", project="default"}`: 50,
		`{host="h1", mode="user", project="p2"}`:      50,
		`{host="h2", mode="user", project="default"}`: 50,
	}})
}
