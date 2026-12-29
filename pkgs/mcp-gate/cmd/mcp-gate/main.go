// Command mcp-gate stands in front of MCPHub as its own tailnet device and
// lets each caller use the hub groups the tailnet policy names for it.
//
// Configuration is via flags or the matching MCP_GATE_-prefixed environment
// variables.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"syscall"

	"github.com/kradalby/kra/web"
	"github.com/peterbourgon/ff/v4"
	"github.com/peterbourgon/ff/v4/ffhelp"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"tailscale.com/client/tailscale/apitype"

	"mcp-gate/gate"
)

var (
	errNoNode   = errors.New("tailnet node not running")
	errStateDir = errors.New("--state-dir is required")
	errHubURL   = errors.New("--hub-url must be an http URL")
)

func main() { os.Exit(run()) }

func run() int {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()

	log := slog.New(slog.NewTextHandler(os.Stdout, nil))
	cmd := newCommand(log)

	err := cmd.ParseAndRun(ctx, os.Args[1:], ff.WithEnvVarPrefix("MCP_GATE"))
	if errors.Is(err, ff.ErrHelp) {
		fmt.Fprintln(os.Stderr, ffhelp.Command(cmd))

		return 0
	}

	if err != nil {
		log.Error("mcp-gate failed", "err", err)

		return 1
	}

	return 0
}

type config struct {
	hostname, stateDir, authKeyFile, localAddr, hubURL *string
}

func newCommand(log *slog.Logger) *ff.Command {
	fs := ff.NewFlagSet("mcp-gate")
	cfg := config{
		hostname:    fs.StringLong("hostname", "mcp-gate", "tailnet device name"),
		stateDir:    fs.StringLong("state-dir", "", "directory for the tailnet device's state"),
		authKeyFile: fs.StringLong("auth-key-file", "", "file with the tailnet key for the first start"),
		localAddr:   fs.StringLong("local-addr", "127.0.0.1:63484", "loopback address for /metrics and /healthz"),
		hubURL:      fs.StringLong("hub-url", "http://127.0.0.1:63481", "where MCPHub listens"),
	}

	return &ff.Command{
		Name:  "mcp-gate",
		Usage: "mcp-gate [FLAGS]",
		Flags: fs,
		Exec:  func(ctx context.Context, _ []string) error { return serve(ctx, log, cfg) },
	}
}

func serve(ctx context.Context, log *slog.Logger, cfg config) error {
	if *cfg.stateDir == "" {
		return errStateDir
	}

	hub, err := url.Parse(*cfg.hubURL)
	if err != nil || hub.Scheme != "http" || hub.Host == "" {
		return fmt.Errorf("%w: %q", errHubURL, *cfg.hubURL)
	}

	k, err := web.NewServer(web.ServerConfig{
		Hostname:        *cfg.hostname,
		LocalAddr:       *cfg.localAddr,
		AuthKeyPath:     *cfg.authKeyFile,
		EnableTailscale: true,
	},
		web.WithLogger(log),
		web.WithTailscaleStateDir(*cfg.stateDir),
		web.WithTailnetHostCheck(),
		web.WithoutOpsHandlers(),
	)
	if err != nil {
		return err
	}

	// Per request, so the node starts with ListenAndServe and not here.
	whois := func(ctx context.Context, addr string) (*apitype.WhoIsResponse, error) {
		lc := k.TailscaleLocalClient()
		if lc == nil {
			return nil, errNoNode
		}

		return lc.WhoIs(ctx, addr)
	}

	// The gate is on the tailnet only: loopback cannot tell callers apart.
	k.HandleTSOnly("/", gate.New(hub, whois, log, prometheus.DefaultRegisterer))
	k.HandleLocal("/metrics", promhttp.Handler())
	k.HandleLocal("/healthz", http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = fmt.Fprintln(w, "ok")
	}))

	return k.ListenAndServe(ctx)
}
