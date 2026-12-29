// Package gate stands in front of MCPHub and lets a caller use the hub groups
// the tailnet policy gives its device at that moment. It keeps no state, so a
// right that ends stops the next call, also in a session that is already open.
package gate

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"tailscale.com/client/tailscale/apitype"

	"mcp-gate/authz"
)

// WhoIs identifies the device behind a tailnet address and its rights here.
type WhoIs func(ctx context.Context, remoteAddr string) (*apitype.WhoIsResponse, error)

// Outcomes, in the log and as a metric label.
const (
	forwarded   = "forwarded"
	refused     = "refused" // closed group, the caller can ask for it
	denied      = "denied"
	unknown     = "unknown" // the caller or its rights could not be read
	unreachable = "unreachable"
)

var errNobody = errors.New("caller not identified")

// groupPath is matched against the escaped path: another spelling of a group,
// such as /mcp%2Fdev, is some other path and needs admin.
var groupPath = regexp.MustCompile(`^/mcp/([A-Za-z0-9_-]+)$`)

// Gate is the handler for the tailnet listener.
type Gate struct {
	whois    WhoIs
	proxy    *httputil.ReverseProxy
	log      *slog.Logger
	requests *prometheus.CounterVec
}

// New returns a gate in front of hub.
func New(hub *url.URL, whois WhoIs, log *slog.Logger, reg prometheus.Registerer) *Gate {
	g := &Gate{
		whois: whois,
		log:   log,
		requests: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "mcp_gate_requests_total",
			Help: "Requests by hub group and what the gate did with them.",
		}, []string{"group", "outcome"}),
	}
	reg.MustRegister(g.requests)

	for _, outcome := range []string{forwarded, refused, denied, unknown, unreachable} {
		g.requests.WithLabelValues("", outcome)
	}

	g.proxy = &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			// Rewrite starts without the caller's X-Forwarded headers.
			pr.SetURL(hub)
			pr.SetXForwarded()
			pr.Out.Host = pr.In.Host
		},
		// No header timeout: a tool call may think for a long time. No added
		// gzip either, which would hold back a stream.
		Transport:     &http.Transport{DisableCompression: true, IdleConnTimeout: time.Minute},
		FlushInterval: -1,
		ErrorLog:      slog.NewLogLogger(log.Handler(), slog.LevelWarn),
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			// A caller that hung up is not a hub failure.
			if r.Context().Err() == nil {
				g.requests.WithLabelValues("", unreachable).Inc()
				log.Error("hub not reached", "err", err)
			}

			http.Error(w, "MCPHub is not reachable", http.StatusBadGateway)
		},
	}

	return g
}

func (g *Gate) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := r.URL.EscapedPath()
	if path == "/healthz" {
		_, _ = fmt.Fprintln(w, "ok")

		return
	}

	device, rights, err := g.identify(r)
	log := g.log.With("device", device)

	if err != nil {
		g.requests.WithLabelValues("", unknown).Inc()
		log.Error("refused, rights unknown", "remote", r.RemoteAddr, "err", err)
		forbid(w)

		return
	}

	var group string
	if m := groupPath.FindStringSubmatch(path); m != nil {
		group = m[1]
	}

	level, canAsk := rights.Level(group)

	switch {
	case group != "" && rights.Open(group):
		// The policy decides by path alone, so nothing else may pick a target.
		r.URL.RawQuery = ""
		g.count(log, group, forwarded)
		g.forward(w, r)
	case rights.Admin():
		g.count(log, "", forwarded)
		g.forward(w, r)
	case group != "" && canAsk:
		g.closed(w, r, log, group, level)
	default:
		g.requests.WithLabelValues("", denied).Inc()
		log.Warn(denied, "path", path[:min(len(path), 128)])
		forbid(w)
	}
}

func (g *Gate) identify(r *http.Request) (string, authz.Rights, error) {
	who, err := g.whois(r.Context(), r.RemoteAddr)
	if err != nil {
		return "", authz.Rights{}, fmt.Errorf("%w: %w", errNobody, err)
	}

	if who == nil || who.Node == nil {
		return "", authz.Rights{}, errNobody
	}

	rights, err := authz.Parse(who.CapMap)

	return strings.TrimSuffix(who.Node.Name, "."), rights, err
}

func (g *Gate) count(log *slog.Logger, group, outcome string) {
	g.requests.WithLabelValues(group, outcome).Inc()
	log.Info(outcome, "group", group)
}

// forward lifts the server's timeouts, which would cut a long call or stream.
func (g *Gate) forward(w http.ResponseWriter, r *http.Request) {
	rc := http.NewResponseController(w)
	if err := errors.Join(rc.SetReadDeadline(time.Time{}), rc.SetWriteDeadline(time.Time{})); err != nil {
		g.log.Warn("long calls may be cut", "err", err)
	}

	g.proxy.ServeHTTP(w, r)
}

func forbid(w http.ResponseWriter) {
	http.Error(w, http.StatusText(http.StatusForbidden), http.StatusForbidden)
}
