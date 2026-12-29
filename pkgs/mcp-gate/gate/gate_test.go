package gate

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/require"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"

	"mcp-gate/authz"
)

const (
	hermes   = `{"groups": ["dev"], "ask": {"elevated": ["picnic-write"], "critical": ["mail-write"]}}`
	critical = `{"groups": ["mail-write"]}`
	admin    = `{"admin": true}`
	call     = `{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"send","arguments":{"to":"SECRET"}}}`
	list     = `{"jsonrpc":"2.0","id":"a","method":"tools/list"}`
)

type seen struct {
	req  *http.Request
	body string
}

type fixture struct {
	gate *Gate
	url  string
	// caps and err are what the next WhoIs answers.
	caps []tailcfg.RawMessage
	err  error
	log  strings.Builder
	hub  []seen
}

func newFixture(t *testing.T, caps ...tailcfg.RawMessage) *fixture {
	t.Helper()

	f := &fixture{caps: caps}

	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		f.hub = append(f.hub, seen{r, string(body)})
		_, _ = io.WriteString(w, "from hub")
	}))
	t.Cleanup(hub.Close)

	u, err := url.Parse(hub.URL)
	require.NoError(t, err)

	f.gate = New(u, func(context.Context, string) (*apitype.WhoIsResponse, error) {
		if f.err != nil {
			return nil, f.err
		}

		return &apitype.WhoIsResponse{
			Node:   &tailcfg.Node{Name: "hermes.example.ts.net."},
			CapMap: tailcfg.PeerCapMap{authz.Cap: f.caps},
		}, nil
	}, slog.New(slog.NewTextHandler(&f.log, nil)), prometheus.NewRegistry())

	srv := httptest.NewServer(f.gate)
	t.Cleanup(srv.Close)
	f.url = srv.URL

	return f
}

func (f *fixture) do(t *testing.T, method, path, body string, header ...string) (int, string) {
	t.Helper()

	req, err := http.NewRequestWithContext(t.Context(), method, f.url+path, strings.NewReader(body))
	require.NoError(t, err)

	for i := 0; i < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}

	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)

	defer func() { _ = resp.Body.Close() }()

	out, err := io.ReadAll(resp.Body)
	require.NoError(t, err)

	return resp.StatusCode, string(out)
}

func TestWhoReachesWhat(t *testing.T) {
	for name, tc := range map[string]struct {
		caps []tailcfg.RawMessage
		path string
		want int
	}{
		"open group":              {[]tailcfg.RawMessage{hermes}, "/mcp/dev", 200},
		"group not named":         {[]tailcfg.RawMessage{hermes}, "/mcp/infra", 403},
		"group named by case":     {[]tailcfg.RawMessage{hermes}, "/mcp/Dev", 403},
		"hub route for all":       {[]tailcfg.RawMessage{hermes}, "/mcp", 403},
		"slash after group":       {[]tailcfg.RawMessage{hermes}, "/mcp/dev/", 403},
		"escaped slash":           {[]tailcfg.RawMessage{hermes}, "/mcp%2Fdev", 403},
		"escaped letter":          {[]tailcfg.RawMessage{hermes}, "/mcp/%64ev", 403},
		"dot segments":            {[]tailcfg.RawMessage{hermes}, "/mcp/dev/../infra", 403},
		"dashboard":               {[]tailcfg.RawMessage{hermes}, "/", 403},
		"hub API":                 {[]tailcfg.RawMessage{hermes}, "/api/servers", 403},
		"no grant":                {nil, "/mcp/dev", 403},
		"malformed grant":         {[]tailcfg.RawMessage{hermes, `{"group": []}`}, "/mcp/dev", 403},
		"health needs no grant":   {nil, "/healthz", 200},
		"admin group":             {[]tailcfg.RawMessage{admin}, "/mcp/infra", 200},
		"admin dashboard":         {[]tailcfg.RawMessage{admin}, "/", 200},
		"admin API":               {[]tailcfg.RawMessage{admin}, "/api/servers?x=1", 200},
		"approved closed group":   {[]tailcfg.RawMessage{hermes, critical}, "/mcp/mail-write", 200},
		"other level is not open": {[]tailcfg.RawMessage{hermes, critical}, "/mcp/infra", 403},
	} {
		t.Run(name, func(t *testing.T) {
			f := newFixture(t, tc.caps...)
			got, _ := f.do(t, "POST", tc.path, call)
			require.Equal(t, tc.want, got)

			if tc.want != 200 || tc.path == "/healthz" {
				require.Empty(t, f.hub)

				return
			}

			require.Len(t, f.hub, 1)
			require.Equal(t, call, f.hub[0].body)
		})
	}
}

func TestUnknownCallerIsRefused(t *testing.T) {
	f := newFixture(t, admin)
	f.err = errors.New("no such peer")

	got, _ := f.do(t, "POST", "/mcp/dev", call)
	require.Equal(t, 403, got)
	require.Empty(t, f.hub)
	require.InDelta(t, 1, testutil.ToFloat64(f.gate.requests.WithLabelValues("", unknown)), 0)
}

func TestClosedGroupStaysConnected(t *testing.T) {
	for name, body := range map[string]string{
		"initialize":   `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}`,
		"discover":     `{"jsonrpc":"2.0","id":1,"method":"server/discover"}`,
		"ping":         `{"jsonrpc":"2.0","id":1,"method":"ping"}`,
		"list":         list,
		"notification": `{"jsonrpc":"2.0","method":"notifications/initialized"}`,
	} {
		t.Run(name, func(t *testing.T) {
			f := newFixture(t, hermes)
			got, out := f.do(t, "POST", "/mcp/picnic-write", body)
			require.Equal(t, 200, got)
			require.Equal(t, "from hub", out)
			require.JSONEq(t, body, f.hub[0].body)
		})
	}

	for _, method := range []string{"GET", "DELETE"} {
		f := newFixture(t, hermes)
		got, _ := f.do(t, method, "/mcp/picnic-write", call, "Mcp-Session-Id", "s1")
		require.Equal(t, 200, got)
		require.Empty(t, f.hub[0].body)
		require.Equal(t, "s1", f.hub[0].req.Header.Get("Mcp-Session-Id"))
	}
}

func TestClosedGroupRefusesToolCalls(t *testing.T) {
	const want = "NOT RUN: mail-write is closed for this device.\n" +
		"Ask tsjit for \"critical\" with its tool request_access, and give your reason.\n" +
		"Then call this tool again."

	type answer struct {
		ID     int `json:"id"`
		Result struct {
			ResultType string `json:"resultType"`
			IsError    bool   `json:"isError"`
			Content    []struct{ Type, Text string }
		} `json:"result"`
	}

	for version, tc := range map[string]struct {
		header     []string
		resultType string
	}{
		"2025-06-18": {nil, ""},
		"2026-07-28": {[]string{"Mcp-Method", "tools/call", "Mcp-Name", "send"}, "complete"},
	} {
		t.Run(version, func(t *testing.T) {
			f := newFixture(t, hermes)
			got, out := f.do(t, "POST", "/mcp/mail-write", call, tc.header...)
			require.Equal(t, 200, got)
			require.Empty(t, f.hub)
			require.NotContains(t, f.log.String(), "SECRET")

			var a answer
			require.NoError(t, json.Unmarshal([]byte(out), &a))
			require.Equal(t, 7, a.ID)
			require.True(t, a.Result.IsError)
			require.Equal(t, tc.resultType, a.Result.ResultType)
			require.Equal(t, want, a.Result.Content[0].Text)
		})
	}
}

func TestClosedGroupRefusesTheRest(t *testing.T) {
	for name, tc := range map[string]struct {
		body   string
		header []string
		want   int
	}{
		"prompt":                {`{"jsonrpc":"2.0","id":1,"method":"prompts/get"}`, nil, 200},
		"resource":              {`{"jsonrpc":"2.0","id":1,"method":"resources/read"}`, nil, 200},
		"unknown method":        {`{"jsonrpc":"2.0","id":1,"method":"x"}`, nil, 200},
		"notification with id":  {`{"jsonrpc":"2.0","id":1,"method":"notifications/x"}`, nil, 200},
		"call without id":       {`{"jsonrpc":"2.0","method":"tools/call"}`, nil, 400},
		"call with null id":     {`{"jsonrpc":"2.0","id":null,"method":"tools/call"}`, nil, 400},
		"batch":                 {`[` + list + `,` + call + `]`, nil, 400},
		"two methods":           {`{"jsonrpc":"2.0","id":1,"method":"tools/list","method":"tools/call"}`, nil, 400},
		"method in other case":  {`{"jsonrpc":"2.0","id":1,"method":"tools/list","Method":"tools/call"}`, nil, 400},
		"two values":            {list + call, nil, 400},
		"answer to the server":  {`{"jsonrpc":"2.0","id":1,"result":{}}`, nil, 400},
		"not JSON":              {`x`, nil, 400},
		"empty":                 {``, nil, 400},
		"compressed":            {list, []string{"Content-Encoding", "gzip"}, 400},
		"too large":             {`{"jsonrpc":"2.0","id":1,"method":"tools/list","params":"` + strings.Repeat("a", maxBody) + `"}`, nil, 400},
		"method hidden in head": {call, []string{"Mcp-Method", "tools/list"}, 200},
	} {
		t.Run(name, func(t *testing.T) {
			f := newFixture(t, hermes)
			got, _ := f.do(t, "POST", "/mcp/picnic-write", tc.body, tc.header...)
			require.Equal(t, tc.want, got)
			require.Empty(t, f.hub)
		})
	}

	f := newFixture(t, hermes)
	got, _ := f.do(t, "PUT", "/mcp/picnic-write", list)
	require.Equal(t, 400, got)
	require.Empty(t, f.hub)
}

func TestHubGetsTheCheckedMethod(t *testing.T) {
	f := newFixture(t, hermes)
	f.do(t, "POST", "/mcp/picnic-write?group=dev", list, "Mcp-Method", "tools/call", "Mcp-Name", "send")
	require.Equal(t, "tools/list", f.hub[0].req.Header.Get("Mcp-Method"))
	require.Empty(t, f.hub[0].req.Header.Get("Mcp-Name"))
	require.Empty(t, f.hub[0].req.URL.RawQuery)
}

func TestHubDoesNotGetForgedForwarding(t *testing.T) {
	f := newFixture(t, hermes)
	f.do(t, "POST", "/mcp/dev", call, "X-Forwarded-For", "10.0.0.1", "X-Forwarded-Host", "evil.example")
	require.Equal(t, "127.0.0.1", f.hub[0].req.Header.Get("X-Forwarded-For"))
	require.NotContains(t, f.hub[0].req.Header.Get("X-Forwarded-Host"), "evil")
}

func TestApprovalOpensAndClosesARunningSession(t *testing.T) {
	f := newFixture(t, hermes)
	send := func() string {
		_, out := f.do(t, "POST", "/mcp/mail-write", call, "Mcp-Session-Id", "s1")

		return out
	}

	require.Contains(t, send(), "NOT RUN")

	f.caps = []tailcfg.RawMessage{hermes, critical}
	require.Equal(t, "from hub", send())

	f.caps = []tailcfg.RawMessage{hermes}
	require.Contains(t, send(), "NOT RUN")
	require.Len(t, f.hub, 1)
}

// The server the gate runs in cuts every answer after a fixed time.
func TestLongCallOutlivesServerTimeout(t *testing.T) {
	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "start ")
		_ = http.NewResponseController(w).Flush()

		time.Sleep(300 * time.Millisecond)

		_, _ = io.WriteString(w, "end")
	}))
	defer hub.Close()

	u, err := url.Parse(hub.URL)
	require.NoError(t, err)

	f := newFixture(t, hermes)
	f.gate = New(u, f.gate.whois, f.gate.log, prometheus.NewRegistry())

	srv := httptest.NewUnstartedServer(f.gate)
	srv.Config.WriteTimeout = 100 * time.Millisecond
	srv.Config.ReadTimeout = 100 * time.Millisecond
	srv.Start()
	defer srv.Close()

	f.url = srv.URL
	_, out := f.do(t, "POST", "/mcp/dev", call)
	require.Equal(t, "start end", out)
}
