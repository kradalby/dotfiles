# Office on krair

1. Quit Office. After switching, open `/Applications/Nix Apps/LuLu.app`.
   Approve extension and filter. Disable automatic approval of installed apps.
2. Set Passive Mode to allow unmatched traffic without creating rules.
   Disable localhost exemption. Keep shared DNS allowed. DNS queries can escape.
3. Import `~/.config/lulu/office.json` after each change. **Import replaces all
   user rules.** If other rules exist, add the five blocks manually.

Verify LuLu logs show blocks. Save and reopen a local file in each app.
Check activation, AutoUpdate and Tailscale.

To undo, remove the five rules. Uninstall LuLu before reverting and switching.
Restore `com.microsoft.office` defaults with `DiagnosticDataTypePreference`
set to `BasicDiagnosticData` and all four experience flags set to true.
