package main

import (
	"github.com/grafana/grafana-foundation-sdk/go/cog"
	"github.com/grafana/grafana-foundation-sdk/go/common"
	"github.com/grafana/grafana-foundation-sdk/go/dashboard"
	"github.com/grafana/grafana-foundation-sdk/go/prometheus"
	"github.com/grafana/grafana-foundation-sdk/go/stat"
	"github.com/grafana/grafana-foundation-sdk/go/timeseries"
)

const (
	promVar = "datasource"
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
