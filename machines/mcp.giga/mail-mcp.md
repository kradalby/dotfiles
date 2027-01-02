# Mail for agents

| Hub group    | Allows                        | Hermes                               | Laptop                                                                  |
| ------------ | ----------------------------- | ------------------------------------ | ----------------------------------------------------------------------- |
| `mail`       | read                          | always                               | always                                                                  |
| `mail-write` | read, flag, move, draft, send | while a `mail-send` approval is open | `claude --mcp-config "$(mcp-hub mail-write)"`, while `elevated` is open |

## Replace a key

On `https://mail.kradalby.no/account`, create an API key with an expiry, permission
mode `Replace`, and allowed IPs `100.123.148.56` and `fd7a:115c:a1e0::d83b:9439`.

- `mail-mcp`: `authenticate`, `jmapMailboxGet`, `jmapMailboxQuery`,
  `jmapEmailGet`, `jmapEmailQuery`, `jmapThreadGet`, `jmapSearchSnippetGet`
- `mail-write-mcp`: the same, plus `jmapEmailCreate`, `jmapEmailUpdate`,
  `jmapIdentityGet`, `jmapEmailSubmissionCreate`, `emailSend`

Store it as `JMAP_MCP_TOKEN=<key>`:

```sh
ragenix --rules secrets/secrets.nix -e secrets/mail-mcp.age
ragenix --rules secrets/secrets.nix -e secrets/mail-write-mcp.age
```
