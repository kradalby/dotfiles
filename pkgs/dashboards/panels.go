package main

import (
	"fmt"
	"strings"

	"github.com/grafana/grafana-foundation-sdk/go/cog"
	"github.com/grafana/grafana-foundation-sdk/go/common"
	"github.com/grafana/grafana-foundation-sdk/go/dashboard"
	"github.com/grafana/grafana-foundation-sdk/go/prometheus"
	"github.com/grafana/grafana-foundation-sdk/go/stat"
	"github.com/grafana/grafana-foundation-sdk/go/table"
	"github.com/grafana/grafana-foundation-sdk/go/timeseries"
)

const (
	promVar = "datasource"

	// Never `.*` for All: node_* carries host for every machine, so a wildcard
	// would sweep guests and unrelated hosts into hypervisor panels.
	onHost = `host=~"$host"`

	// nodeExporterFullUID is the pinned grafana.com 1860 dashboard; host
	// hardware lives there, not here.
	nodeExporterFullUID = "rYdddlPWk"
)

func promDS() common.DataSourceRef {
	return common.DataSourceRef{Type: new("prometheus"), Uid: new("${" + promVar + "}")}
}

func promVariable() *dashboard.DatasourceVariableBuilder {
	return dashboard.NewDatasourceVariableBuilder(promVar).Label("Prometheus").Type("prometheus")
}

func prom(expr, legendFmt string) *prometheus.DataqueryBuilder {
	return prometheus.NewDataqueryBuilder().Expr(expr).LegendFormat(legendFmt)
}

func promInstant(expr, legendFmt string) *prometheus.DataqueryBuilder {
	return prom(expr, legendFmt).Instant()
}

func legend(calcs ...string) *common.VizLegendOptionsBuilder {
	return common.NewVizLegendOptionsBuilder().
		ShowLegend(true).
		DisplayMode(common.LegendDisplayModeTable).
		Placement(common.LegendPlacementBottom).
		Calcs(calcs)
}

func simpleLegend() *common.VizLegendOptionsBuilder {
	return common.NewVizLegendOptionsBuilder().
		ShowLegend(true).
		DisplayMode(common.LegendDisplayModeList).
		Placement(common.LegendPlacementBottom)
}

// palette gives each series its own colour; the SDK's default paints them alike.
func palette() *dashboard.FieldColorBuilder {
	return dashboard.NewFieldColorBuilder().Mode(dashboard.FieldColorModeIdPaletteClassic)
}

func graph(title, desc, unit string, span uint32) *timeseries.PanelBuilder {
	return timeseries.NewPanelBuilder().
		Title(title).Description(desc).Unit(unit).
		Span(span).Height(9).FillOpacity(10).
		ColorScheme(palette()).
		Legend(legend("lastNotNull", "max", "mean"))
}

func stacked(p *timeseries.PanelBuilder) *timeseries.PanelBuilder {
	return p.Stacking(common.NewStackingConfigBuilder().Mode(common.StackingModeNormal))
}

// queries names each query of a panel. Grafana rejects queries sharing an ID, and
// an empty ID counts, which shows an error and drops a series.
func queries(targets ...*prometheus.DataqueryBuilder) []*prometheus.DataqueryBuilder {
	for i, t := range targets {
		t.RefId(string(rune('A' + i)))
	}

	return targets
}

func tile(title, desc, unit string, targets ...*prometheus.DataqueryBuilder) *stat.PanelBuilder {
	p := stat.NewPanelBuilder().
		Title(title).Description(desc).Unit(unit).
		Datasource(promDS()).Span(6).Height(4).
		GraphMode(common.BigValueGraphModeNone).
		// Vertical puts values side by side. Stacked, the second value overflows a
		// tile this short and is simply not shown.
		Orientation(common.VizOrientationVertical).
		// The default thresholds paint any number above 80 red, which says nothing.
		ColorScheme(dashboard.NewFieldColorBuilder().Mode(dashboard.FieldColorModeIdFixed).FixedColor("text")).
		ReduceOptions(common.NewReduceDataOptionsBuilder().Calcs([]string{"lastNotNull"}))
	for _, t := range queries(targets...) {
		p = p.WithTarget(t)
	}

	return p
}

func threshold(steps ...dashboard.Threshold) *dashboard.ThresholdsConfigBuilder {
	return dashboard.NewThresholdsConfigBuilder().Mode(dashboard.ThresholdsModeAbsolute).Steps(steps)
}

type row struct {
	title     string
	collapsed bool
	// repeat names a variable to repeat the row for, one copy per value.
	repeat string
	panels []cog.Builder[dashboard.Panel]
}

// withRows lays rows out in order. A collapsed row must own its panels, or they
// show outside it; an open row is only a header above the panels that follow.
//
//nolint:staticcheck // v1 model required for portable file-based provisioning
func withRows(b *dashboard.DashboardBuilder, rows []row) *dashboard.DashboardBuilder {
	for _, r := range rows {
		header := dashboard.NewRowBuilder(r.title)
		if r.repeat != "" {
			header = header.Repeat(r.repeat)
		}

		if r.collapsed {
			header = header.Collapsed(true)
			for _, p := range r.panels {
				header = header.WithPanel(p)
			}

			b = b.WithRow(header)

			continue
		}

		b = b.WithRow(header)
		for _, p := range r.panels {
			b = b.WithPanel(p)
		}
	}

	return b
}

// sel fills a selector body into a metric, so every query is scoped the same way.
func sel(metric, scope string, extra ...string) string {
	return metric + "{" + strings.Join(append([]string{scope}, extra...), ",") + "}"
}

func chart(title, desc, unit string, span uint32, targets ...*prometheus.DataqueryBuilder) *timeseries.PanelBuilder {
	p := graph(title, desc, unit, span).Datasource(promDS())
	for _, t := range queries(targets...) {
		p = p.WithTarget(t)
	}

	return p
}

func at(value float64, color string) dashboard.Threshold {
	return dashboard.Threshold{Value: new(value), Color: color}
}

func steps(base string, from ...dashboard.Threshold) dashboard.ThresholdsConfig {
	return dashboard.ThresholdsConfig{
		Mode:  dashboard.ThresholdsModeAbsolute,
		Steps: append([]dashboard.Threshold{{Color: base}}, from...),
	}
}

func colorBy(t dashboard.ThresholdsConfig) []dashboard.DynamicConfigValue {
	return []dashboard.DynamicConfigValue{
		{Id: "color", Value: map[string]any{"mode": "thresholds"}},
		{Id: "thresholds", Value: t},
	}
}

func count(title, desc string, targets ...*prometheus.DataqueryBuilder) *stat.PanelBuilder {
	return tile(title, desc, "none", targets...).Span(4).ColorMode(common.BigValueColorModeValue)
}

func states(values map[string]string) dashboard.ValueMapping {
	opts := map[string]dashboard.ValueMappingResult{}
	for value, label := range values {
		text, color, _ := strings.Cut(label, ":")
		opts[value] = dashboard.ValueMappingResult{Text: new(text), Color: new(color)}
	}

	return dashboard.ValueMapping{ValueMap: &dashboard.ValueMap{Type: dashboard.MappingTypeValueToText, Options: opts}}
}

// cell is one column of a per-hypervisor or per-VM table: an instant query
// whose labels key the row, and how to show its value.
type cell struct {
	name, expr string
	props      []dashboard.DynamicConfigValue
}

func unit(u string) dashboard.DynamicConfigValue {
	return dashboard.DynamicConfigValue{Id: "unit", Value: u}
}

func mapped(mapping dashboard.ValueMapping) []dashboard.DynamicConfigValue {
	return []dashboard.DynamicConfigValue{
		{Id: "mappings", Value: []dashboard.ValueMapping{mapping}},
		{Id: "custom.cellOptions", Value: map[string]any{"type": "color-text"}},
	}
}

// nodeExporterFull opens the clicked machine in Node Exporter Full. job and
// instance come from a hidden column, since IncusOS and NixOS hosts differ in
// both.
func nodeExporterFull() map[string]any {
	return map[string]any{
		"title": "Node Exporter Full for ${__value.raw}",
		"url":   "/d/" + nodeExporterFullUID + "?${__url_time_range}&var-job=${__data.fields.job}&var-node=${__data.fields.instance}",
	}
}

// keyColumn names a key column and gives it links; with two, a click offers
// both.
func keyColumn(title string, links ...map[string]any) []dashboard.DynamicConfigValue {
	return []dashboard.DynamicConfigValue{
		{Id: "displayName", Value: title},
		{Id: "links", Value: links},
	}
}

// exporterOf names the job and instance serving a host's node_* series: nodes
// on NixOS, incus on IncusOS, which has no node exporter of its own.
func exporterOf(scope string) string {
	return exporterUp(scope, "host, job, instance")
}

// exporterUp is a machine's up as its node exporter reports it, and as the
// incus job does only where there is no node exporter. A NixOS hypervisor is
// in both jobs, and taking either would call it up while its exporter is dead.
func exporterUp(scope, by string) string {
	nodes := sel("up", scope, `job="nodes"`)

	return `(max by (` + by + `) (` + nodes + `) or max by (` + by + `) (` + sel("up", scope, `job="incus"`) + ` unless on (host) ` + nodes + `))`
}

// grid merges the instant queries of its columns into one row per label set.
// Only the labels the queries aggregate by survive, so they become the key
// columns.
func grid(title, desc string, cols ...cell) *table.PanelBuilder {
	p := table.NewPanelBuilder().
		Title(title).Description(desc).
		Datasource(promDS()).
		Span(24).Height(8).
		// Grafana's default of 150px pushes a wide table's last columns out of
		// sight at 1920px.
		MinWidth(70)

	rename := map[string]string{}
	targets := make([]*prometheus.DataqueryBuilder, 0, len(cols))

	for _, c := range cols {
		targets = append(targets, promInstant(c.expr, "").Format(prometheus.PromQueryFormatTable))
	}

	for i, t := range queries(targets...) {
		p = p.WithTarget(t)
		rename[fmt.Sprintf("Value #%c", 'A'+i)] = cols[i].name

		if cols[i].props != nil {
			p = p.OverrideByName(cols[i].name, cols[i].props)
		}
	}

	return p.
		WithTransformation(dashboard.DataTransformerConfig{Id: "merge", Options: map[string]any{}}).
		WithTransformation(dashboard.DataTransformerConfig{Id: "organize", Options: map[string]any{
			"excludeByName": map[string]bool{"Time": true},
			"renameByName":  rename,
		}})
}

// abovePanels shows a dashboard link in the header. The SDK defaults every link
// into the controls menu, where nobody looks, and has no setter to undo it.
type abovePanels struct {
	*dashboard.DashboardLinkBuilder
}

func (a abovePanels) Build() (dashboard.DashboardLink, error) {
	l, err := a.DashboardLinkBuilder.Build()
	l.Placement = nil

	return l, err
}

// textColored paints a table cell's text by thresholds; based on "text", a value
// stays plain until it crosses one.
func textColored(t dashboard.ThresholdsConfig) []dashboard.DynamicConfigValue {
	return append(colorBy(t), dashboard.DynamicConfigValue{Id: "custom.cellOptions", Value: map[string]any{"type": "color-text"}})
}

// redFromOne leaves a count of problems plain at zero and paints it red from one.
func redFromOne() dashboard.ThresholdsConfig { return steps("text", at(1, "red")) }

// percentCell is text, not a gauge: a column of bars is loud even when all is well.
func percentCell() []dashboard.DynamicConfigValue {
	return append([]dashboard.DynamicConfigValue{unit("percent"), {Id: "decimals", Value: 0}},
		textColored(steps("text", at(80, "orange"), at(90, "red")))...)
}

// hidden keeps a field for data links and merging but out of sight.
func hidden() []dashboard.DynamicConfigValue {
	return []dashboard.DynamicConfigValue{{Id: "custom.hidden", Value: true}}
}

// sortedBy sorts a table by field, then by each of then ascending, so rows
// that tie keep a stable, readable order.
func sortedBy(field string, desc bool, then ...string) []cog.Builder[common.TableSortByFieldState] {
	out := []cog.Builder[common.TableSortByFieldState]{common.NewTableSortByFieldStateBuilder().DisplayName(field).Desc(desc)}
	for _, f := range then {
		out = append(out, common.NewTableSortByFieldStateBuilder().DisplayName(f))
	}

	return out
}

// pickMany is a Prometheus-backed variable that selects any number of values,
// All by default.
func pickMany(name, label, query string) *dashboard.QueryVariableBuilder {
	return dashboard.NewQueryVariableBuilder(name).
		Label(label).
		Datasource(promDS()).
		Query(dashboard.StringOrMap{String: new(query)}).
		Refresh(dashboard.VariableRefreshOnTimeRangeChanged).
		Sort(dashboard.VariableSortAlphabeticalAsc).
		Multi(true).
		IncludeAll(true).
		Current(dashboard.VariableOption{
			Text:  dashboard.StringOrArrayOfString{String: new("All")},
			Value: dashboard.StringOrArrayOfString{String: new("$__all")},
		})
}
