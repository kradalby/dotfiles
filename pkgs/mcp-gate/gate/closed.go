package gate

import (
	"bytes"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
)

// maxBody is ample for connecting and listing, all a closed group forwards.
const maxBody = 1 << 20

// invalidRequest is JSON-RPC's code for a request the server does not take.
const invalidRequest = -32600

// listing is what a closed group still answers. It lets a client stay
// connected, so it needs no restart after an approval.
var listing = map[string]bool{
	"initialize":               true,
	"server/discover":          true,
	"ping":                     true,
	"tools/list":               true,
	"prompts/list":             true,
	"resources/list":           true,
	"resources/templates/list": true,
}

var errUnreadable = errors.New("request not understood")

// message is a JSON-RPC request or notification. Parsing is strict (no unknown
// or repeated field, exact case), so the hub cannot read it differently.
type message struct {
	JSONRPC string         `json:"jsonrpc"`
	ID      jsontext.Value `json:"id,omitzero"`
	Method  string         `json:"method"`
	Params  jsontext.Value `json:"params,omitzero"`
}

type response struct {
	JSONRPC string         `json:"jsonrpc"`
	ID      jsontext.Value `json:"id,omitzero"`
	Result  *toolResult    `json:"result,omitzero"`
	Error   *rpcError      `json:"error,omitzero"`
}

type toolResult struct {
	// ResultType is required from MCP 2026-07-28 and unknown before it.
	ResultType string    `json:"resultType,omitzero"`
	Content    []content `json:"content"`
	IsError    bool      `json:"isError"`
}

type content struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

// closed serves a group the caller can ask for but not use now.
func (g *Gate) closed(w http.ResponseWriter, r *http.Request, log *slog.Logger, group, level string) {
	r.URL.RawQuery = ""
	// Header copies of what the body says; the hub must not trust the caller's.
	modern := r.Header.Get("Mcp-Method") != ""
	r.Header.Del("Mcp-Method")
	r.Header.Del("Mcp-Name")

	if r.Method == http.MethodGet || r.Method == http.MethodDelete {
		setBody(r, nil)
		g.count(log, group, forwarded)
		g.forward(w, r)

		return
	}

	msg, err := readMessage(w, r)
	if err != nil {
		g.count(log, group, refused)
		reply(w, http.StatusBadRequest, response{Error: &rpcError{invalidRequest, err.Error()}})

		return
	}

	notification := msg.ID == nil

	switch {
	case notification && strings.HasPrefix(msg.Method, "notifications/"), !notification && listing[msg.Method]:
		body, err := json.Marshal(msg)
		if err != nil {
			g.count(log, group, refused)
			forbid(w)

			return
		}

		if modern {
			r.Header.Set("Mcp-Method", msg.Method)
		}

		setBody(r, body)
		g.count(log, group, forwarded)
		g.forward(w, r)
	case notification:
		g.count(log, group, refused)
		reply(w, http.StatusBadRequest, response{Error: &rpcError{invalidRequest, errUnreadable.Error()}})
	case msg.Method == "tools/call":
		result := &toolResult{Content: []content{{"text", refusal(group, level)}}, IsError: true}
		if modern {
			result.ResultType = "complete"
		}

		g.count(log, group, refused)
		reply(w, http.StatusOK, response{ID: msg.ID, Result: result})
	default:
		g.count(log, group, refused)
		reply(w, http.StatusOK, response{ID: msg.ID, Error: &rpcError{invalidRequest, refusal(group, level)}})
	}
}

func refusal(group, level string) string {
	return fmt.Sprintf(`NOT RUN: %s is closed for this device.
Ask tsjit for %q with its tool request_access, and give your reason.
Then call this tool again.`, group, level)
}

func readMessage(w http.ResponseWriter, r *http.Request) (message, error) {
	if r.Method != http.MethodPost || r.Header.Get("Content-Encoding") != "" {
		return message{}, errUnreadable
	}

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
	if err != nil {
		return message{}, errUnreadable
	}

	var msg message
	if err := json.Unmarshal(body, &msg, json.RejectUnknownMembers(true)); err != nil {
		return message{}, errUnreadable
	}

	// An id is a string or a number; null or anything else is no request.
	if k := msg.ID.Kind(); msg.JSONRPC != "2.0" || msg.ID != nil && k != '"' && k != '0' {
		return message{}, errUnreadable
	}

	return msg, nil
}

func setBody(r *http.Request, body []byte) {
	r.Body = io.NopCloser(bytes.NewReader(body))
	r.ContentLength = int64(len(body))
	r.TransferEncoding = nil
	r.Header.Del("Content-Length")
	r.Header.Del("Content-Encoding")

	if len(body) == 0 {
		r.Body = http.NoBody

		return
	}

	r.Header.Set("Content-Length", strconv.Itoa(len(body)))
	r.Header.Set("Content-Type", "application/json")
}

func reply(w http.ResponseWriter, status int, resp response) {
	resp.JSONRPC = "2.0"

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.MarshalWrite(w, resp)
}
