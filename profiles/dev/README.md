# Dev box profile

## GitHub tokens

One fine-grained token per box, on kradalby's account, with no expiry. kradalby makes
them and puts them in setec; an agent never handles a value. Repositories,
permissions and a link that fills in GitHub's form are in `docs/github-tokens.md` of
the infrastructure repo.

| setec name                 | Used by                                             |
| -------------------------- | --------------------------------------------------- |
| `github/dev-ldn/token`     | dev.ldn: `git` and `gh`                             |
| `github/dev-giga/token`    | dev.giga: `git` and `gh`                            |
| `github/hs-all/token`      | dev.ldn, dev.giga: `gh-hs-all`, see below           |
| `github/deploy-giga/token` | [deploy.giga](../../machines/deploy.giga)           |
| `github/hs-up/token`       | dev.ldn, dev.giga: `gh-hs-up`, pushes to `juanfont` |

`github/hs-up/token` belongs to the account `juanfont`: rotate it from there.

`github/hs-all/token` is the exception: a classic token, scope `public_repo`, kept by
decision. Agents open pull requests at `juanfont/headscale`, and a fine-grained token
cannot do that in another owner's repository. It is the broadest GitHub credential on
a dev box: it writes to every public repository of kradalby, and the scope covers
collaborators and webhooks too. Use it for those pull requests only.

### Limits

- A token acts as kradalby. What it may write, it may also merge: only the rules on
  the default branch stop a push.
- A fine-grained token reaches repositories of one owner. Other public repositories are
  read-only.
- A new repository is closed to a fine-grained token until it is added at GitHub.
- GitHub removes a token that nothing used for a year, also one with no expiry.

### Rotate one

Do this when you want to, and at once after a leak. In your own browser and on your
own device:

1. After a leak, first delete the token at
   <https://github.com/settings/personal-access-tokens>, then make it again from its
   link. Otherwise open it there and choose "Regenerate token", which keeps its
   repositories and permissions. The classic token is at
   <https://github.com/settings/tokens>: scope `public_repo`, nothing more. Either way
   the old value stops, and the box cannot push until step 4.
2. Open level `secrets-write`, then store the value. `setec put` asks for it, so it
   stays out of the shell history:

   ```sh
   export SETEC_SERVER=https://setec.dalby.ts.net
   setec put <name>
   setec activate <name> <version>
   ```

3. [Flush both setec caches](../../machines/ts1p.giga/README.md#after-you-rotate-a-secret).
4. On each box that uses it: `sudo systemctl start setec-secrets`. Its log must not
   say "fetch failed". No restart: `git` and `gh` read the file on every call.
5. Prove it on the box. A private repository, since anyone can read a public one; for
   `github/hs-all/token`, `gh-hs-all api user --jq .login` instead:

   ```sh
   gh api repos/kradalby/infrastructure --jq .full_name
   git -C ~/git/dotfiles push --dry-run origin HEAD:refs/heads/token-test
   ```

6. Delete the old version: `setec delete-version <name> <version>`.

After a leak, also read the account's [security log](https://github.com/settings/security-log)
and, in each repository the token reached, the branches, tags, workflow runs and
open pull requests since the leak.

If someone was on the box itself, every secret in `/var/lib/setec-secrets` there
leaked too: all agents are one user. Rotate them all.
