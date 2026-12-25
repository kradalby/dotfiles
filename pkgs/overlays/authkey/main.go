// authkey issues and rotates Tailscale/headscale pre-auth keys for use in this
// repository. It is not meant as a standalone tool — the agenix rotation is
// specific to my setup.
//
// One binary, three control planes selected by a short name:
//
//	authkey kradalby   # Tailscale SaaS (kradalby.no tailnet)
//	authkey headscale  # headscale.kradalby.no
//	authkey sfiber     # headscale.sandefjordfiber.no
//	authkey all        # all three, each into its default secret
//
// headscale main (0.30+) speaks the Tailscale-compatible v2 OAuth + key API, so
// the same Tailscale Go client works against it by pointing BaseURL/token URL at
// the headscale instance.
//
// OAuth client credentials are resolved from the ts1p vault via the `secret`
// CLI (setec → 1Password); no env vars needed.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path"
	"slices"
	"strings"
	"time"

	"golang.org/x/oauth2/clientcredentials"
	"tailscale.com/client/tailscale" //nolint:staticcheck // v2 client migration pending; the v1 key API still works
)

type platform struct {
	baseURL  string // "" → api.tailscale.com (Tailscale SaaS)
	tokenURL string
	tailnet  string
	secret   string // default agenix .age file to rotate
	credID   string // ts1p secret name holding the OAuth client id
	credKey  string // ts1p secret name holding the OAuth client secret
}

// Confirm headscale tokenURL path + tailnet segment against the live
// server (v2 OAuth is main-only, undocumented); fix here if they differ.
var platforms = map[string]platform{
	"kradalby": {
		tokenURL: "https://login.tailscale.com/api/v2/oauth/token",
		tailnet:  "kradalby.no",
		secret:   "tailscale-preauthkey.age",
		credID:   "tailscale/kradalby/oauth/client-id",
		credKey:  "tailscale/kradalby/oauth/client-secret",
	},
	"headscale": {
		baseURL:  "https://headscale.kradalby.no",
		tokenURL: "https://headscale.kradalby.no/api/v2/oauth/token",
		tailnet:  "-",
		secret:   "headscale-client-preauthkey.age",
		credID:   "authkey-headscale-client-id",
		credKey:  "authkey-headscale-client-secret",
	},
	"sfiber": {
		baseURL:  "https://headscale.sandefjordfiber.no",
		tokenURL: "https://headscale.sandefjordfiber.no/api/v2/oauth/token",
		tailnet:  "-",
		secret:   "headscale-sfiber-client-preauthkey.age",
		credID:   "authkey-sfiber-client-id",
		credKey:  "authkey-sfiber-client-secret",
	},
}

// order is the fixed iteration order for the "all" target.
var order = []string{"kradalby", "headscale", "sfiber"}

var (
	tags     = flag.String("tags", "tag:server", "comma-separated tags to stamp on the key")
	secret   = flag.String("secret", "", "agenix .age secret to rotate, overrides the platform default")
	expiry   = flag.Duration("expiry", 24*time.Hour, "key expiry")
	reusable = flag.Bool("reusable", false, "issue a reusable key (default: single-use)")
	rotate   = flag.Bool("rotate", false, "write the key into the agenix secret (default: print to stdout)")
	commit   = flag.Bool("commit", false, "git commit the rotated secret (implies -rotate)")
)

func usage() {
	fmt.Fprintf(os.Stderr, "usage: authkey <kradalby|headscale|sfiber|all> [flags]\n")
	flag.PrintDefaults()
}

func main() {
	flag.Usage = usage
	target, err := parseArgs(flag.CommandLine, os.Args[1:])
	if err != nil {
		usage()
		os.Exit(2)
	}

	if err := run(target); err != nil {
		slog.Error("authkey", "err", err)
		os.Exit(1)
	}
}

func parseArgs(fs *flag.FlagSet, args []string) (string, error) {
	// The documented platform-first syntax must not stop flag parsing.
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		args = append(slices.Clone(args[1:]), args[0])
	}
	if err := fs.Parse(args); err != nil {
		return "", err
	}
	if fs.NArg() != 1 {
		return "", errors.New("exactly one platform is required")
	}
	return fs.Arg(0), nil
}

func run(target string) error {
	if *commit {
		*rotate = true
	}

	tailscale.I_Acknowledge_This_API_Is_Unstable = true

	tagList := parseTags(*tags)
	if len(tagList) == 0 {
		return errors.New("at least one tag is required")
	}

	var names []string
	switch target {
	case "all":
		if *secret != "" {
			return errors.New("-secret cannot be combined with 'all' (each platform has its own secret)")
		}
		names = order
	default:
		if _, ok := platforms[target]; !ok {
			return fmt.Errorf("unknown platform %q (want: kradalby, headscale, sfiber, all)", target)
		}
		names = []string{target}
	}

	for _, name := range names {
		p := platforms[name]
		secretFile := p.secret
		if *secret != "" {
			secretFile = *secret
		}

		key, expires, err := issue(p, tagList, *expiry, *reusable)
		if err != nil {
			return fmt.Errorf("[%s] issuing key: %w", name, err)
		}

		if *rotate {
			if err := rotateSecret(secretFile, key, *commit); err != nil {
				return fmt.Errorf("[%s] rotating %s: %w", name, secretFile, err)
			}
			slog.Info("rotated secret", "platform", name, "secret", secretFile, "expires", expires.Format(time.RFC3339))
		} else {
			slog.Info("issued key", "platform", name, "expires", expires.Format(time.RFC3339))
			if len(names) > 1 {
				fmt.Printf("%s\t%s\n", name, key)
			} else {
				os.Stdout.WriteString(key)
			}
		}
	}
	return nil
}

func parseTags(s string) []string {
	var out []string
	for t := range strings.SplitSeq(s, ",") {
		if t = strings.TrimSpace(t); t != "" {
			out = append(out, t)
		}
	}
	return out
}

// issue mints a preauthorized key on the platform's control plane. Keys are
// single-use unless reusable is set; single-use is the safe default because a
// spent key at rest cannot be replayed to join a node.
func issue(p platform, tagList []string, expiry time.Duration, reusable bool) (string, time.Time, error) {
	clientID, err := resolveSecret(p.credID)
	if err != nil {
		return "", time.Time{}, fmt.Errorf("resolving client id: %w", err)
	}
	clientSecret, err := resolveSecret(p.credKey)
	if err != nil {
		return "", time.Time{}, fmt.Errorf("resolving client secret: %w", err)
	}

	creds := clientcredentials.Config{
		ClientID:     clientID,
		ClientSecret: clientSecret,
		TokenURL:     p.tokenURL,
	}
	c := tailscale.NewClient(p.tailnet, nil) //nolint:staticcheck // see import note
	if p.baseURL != "" {
		c.BaseURL = p.baseURL
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	c.HTTPClient = creds.Client(ctx)

	key, meta, err := c.CreateKeyWithExpiry(ctx, keyCapabilities(tagList, reusable), expiry)
	if err != nil {
		return "", time.Time{}, err
	}
	return key, meta.Expires, nil
}

// keyCapabilities builds the create-capabilities for a pre-auth key. Split out
// so the single-use default is testable without a control-plane call.
func keyCapabilities(tagList []string, reusable bool) tailscale.KeyCapabilities {
	return tailscale.KeyCapabilities{
		Devices: tailscale.KeyDeviceCapabilities{
			Create: tailscale.KeyDeviceCreateCapabilities{
				Reusable:      reusable,
				Ephemeral:     false,
				Preauthorized: true,
				Tags:          tagList,
			},
		},
	}
}

// resolveSecret reads a value from the ts1p vault via the `secret` CLI (on PATH,
// like agenix/git below).
func resolveSecret(name string) (string, error) {
	out, err := exec.Command("secret", name).Output()
	if err != nil {
		return "", fmt.Errorf("secret %s: %w", name, err)
	}
	v := strings.TrimSpace(string(out))
	if v == "" {
		return "", fmt.Errorf("secret %s: empty", name)
	}
	return v, nil
}

// rotateSecret writes key into the agenix .age file and optionally commits it.
func rotateSecret(secretFile, key string, commit bool) error {
	root, err := dotfilesRoot()
	if err != nil {
		return err
	}
	rulesPath := path.Join(root, "secrets", "secrets.nix")
	keyPath := path.Join(root, "secrets", secretFile)

	// agenix takes piped stdin as the new cleartext, so the key never lands in
	// the process table. It looks FILE up verbatim in the rules, so pass the
	// bare name, never a path. The trailing newline matches the previous `echo` payload.
	cmd := exec.Command("agenix", "-e", secretFile)
	cmd.Env = append(os.Environ(), "AGENIX_RULES="+rulesPath)
	cmd.Stdin = strings.NewReader(key + "\n")
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("agenix: %s: %w", out, err)
	}

	if commit {
		// Run git against the repo the secret actually lives in, not the
		// process cwd, so -commit works from a worktree.
		cmd := exec.Command("git", "-C", root, "commit", "--signoff",
			"--message", fmt.Sprintf("secret: rotate %s", strings.TrimSuffix(secretFile, ".age")),
			keyPath)
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("git commit: %s: %w", out, err)
		}
	}
	return nil
}

// dotfilesRoot finds the dotfiles checkout to rotate secrets in: the nearest
// ancestor of the cwd that looks like this repo — secrets/secrets.nix AND a
// flake.nix AND a .git — so it works from any worktree without ever writing
// a freshly minted key into some other repo that happens to have a
// secrets/ dir. Falls back to ~/git/dotfiles when run from elsewhere.
func dotfilesRoot() (string, error) {
	if wd, err := os.Getwd(); err == nil {
		for dir := wd; ; {
			if fileExists(path.Join(dir, "secrets", "secrets.nix")) &&
				fileExists(path.Join(dir, "flake.nix")) &&
				fileExists(path.Join(dir, ".git")) {
				return dir, nil
			}
			parent := path.Dir(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("getting home dir: %w", err)
	}
	return path.Join(home, "git", "dotfiles"), nil
}

// fileExists reports whether the path exists (file or dir — worktrees have a
// .git file, checkouts a .git dir).
func fileExists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}
