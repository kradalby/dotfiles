// Package authz reads what the tailnet policy lets a caller do on MCPHub.
package authz

import (
	"encoding/json/v2"
	"errors"
	"fmt"
	"maps"
	"slices"

	"tailscale.com/tailcfg"
	"tailscale.com/tailcfg/peercap"
)

// Cap is the capability a grant names in its app block.
const Cap peercap.Cap = "kradalby.no/cap/mcphub"

// ErrMalformed marks a grant value that does not parse.
var ErrMalformed = errors.New("malformed grant")

type grant struct {
	Groups []string            `json:"groups"`
	Ask    map[string][]string `json:"ask"`
	Admin  bool                `json:"admin"`
}

// Rights is the sum of every grant that counts for a caller right now. The
// zero value allows nothing.
type Rights struct {
	admin bool
	open  map[string]bool
	ask   map[string]string
}

// Parse adds up the values of Cap. One value that does not parse refuses the
// caller everything, so a typo in the policy is seen and never opens anything.
func Parse(caps tailcfg.PeerCapMap) (Rights, error) {
	r := Rights{open: map[string]bool{}, ask: map[string]string{}}

	for _, raw := range caps[Cap] {
		var g grant
		if err := json.Unmarshal([]byte(raw), &g, json.RejectUnknownMembers(true)); err != nil {
			return Rights{}, fmt.Errorf("%w: %w", ErrMalformed, err)
		}

		r.admin = r.admin || g.Admin

		for _, group := range g.Groups {
			r.open[group] = true
		}

		// Sorted, so a group under two levels always names the same one.
		for _, level := range slices.Sorted(maps.Keys(g.Ask)) {
			for _, group := range g.Ask[level] {
				if have, ok := r.ask[group]; !ok || level < have {
					r.ask[group] = level
				}
			}
		}
	}

	return r, nil
}

// Admin reports whether the caller may use everything.
func (r Rights) Admin() bool { return r.admin }

// Open reports whether the caller may use group.
func (r Rights) Open(group string) bool { return r.admin || r.open[group] }

// Level names the approval that would open group, if the caller can ask for one.
func (r Rights) Level(group string) (string, bool) {
	level, ok := r.ask[group]

	return level, ok
}
