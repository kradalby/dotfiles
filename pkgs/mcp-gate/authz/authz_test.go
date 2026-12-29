package authz

import (
	"testing"

	"github.com/stretchr/testify/require"
	"tailscale.com/tailcfg"
)

func caps(values ...tailcfg.RawMessage) tailcfg.PeerCapMap {
	return tailcfg.PeerCapMap{Cap: values}
}

func TestGrantsAddUp(t *testing.T) {
	r, err := Parse(caps(
		`{"groups": ["dev"], "ask": {"elevated": ["picnic-write"], "critical": ["mail-write"]}}`,
		`{"groups": ["picnic-write"]}`,
	))
	require.NoError(t, err)
	require.False(t, r.Admin())
	require.True(t, r.Open("dev"))
	require.True(t, r.Open("picnic-write"))
	require.False(t, r.Open("mail-write"))
	require.False(t, r.Open("Dev"))

	level, ok := r.Level("mail-write")
	require.True(t, ok)
	require.Equal(t, "critical", level)

	_, ok = r.Level("infra")
	require.False(t, ok)
}

func TestAdminOpensEverything(t *testing.T) {
	r, err := Parse(caps(`{"admin": true}`))
	require.NoError(t, err)
	require.True(t, r.Admin())
	require.True(t, r.Open("anything"))
}

func TestNoGrantAllowsNothing(t *testing.T) {
	r, err := Parse(tailcfg.PeerCapMap{"kradalby.no/cap/other": {`{"admin": true}`}})
	require.NoError(t, err)
	require.False(t, r.Admin())
	require.False(t, r.Open("dev"))
}

func TestOneMalformedValueRefusesEverything(t *testing.T) {
	for name, bad := range map[string]tailcfg.RawMessage{
		"misspelled field": `{"group": ["infra"]}`,
		"other case":       `{"Admin": true}`,
		"wrong type":       `{"groups": "infra"}`,
		"string admin":     `{"admin": "true"}`,
		"twice":            `{"admin": false, "admin": true}`,
		"not an object":    `["infra"]`,
		"not JSON":         `{`,
	} {
		t.Run(name, func(t *testing.T) {
			r, err := Parse(caps(`{"admin": true, "groups": ["dev"]}`, bad))
			require.ErrorIs(t, err, ErrMalformed)
			require.False(t, r.Open("dev"))
		})
	}
}
