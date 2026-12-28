# Office on krair

Home Manager writes [Office privacy preferences](https://learn.microsoft.com/en-us/microsoft-365-apps/privacy/mac-privacy-preferences).
They are user defaults. Essential services can still connect. Leave licensing
helpers enabled and keep Microsoft AutoUpdate on AutomaticDownload (its default).

## Activate the filter

1. Quit Office. After switching, launch `/Applications/Nix Apps/LuLu.app`.
   Approve Objective-See's network extension and content filter in macOS.
   Leave automatic approval of installed apps off. Setup may briefly prompt for
   other apps before Passive Mode is enabled.
2. In [LuLu settings](https://objective-see.org/products/lulu.html), use Passive
   Mode, allow unmatched connections and create no rules. Leave Block Mode off.
   Disable the localhost exception. Keep resolver DNS allowed to protect shared
   macOS DNS sockets. This permits DNS lookups and precludes strict isolation.
3. Export existing rules first. **Import replaces every user-created rule.**
   Only import `~/.config/lulu/office.json` into a profile without other user
   rules. Otherwise add the entries individually. Repeat after policy changes.
   Check that all five blocks are enabled, with no overlapping allows. Directory
   rules cover embedded helpers under each app's Contents folder. Check for
   moved apps, new external helpers and changed signing identities after updates.
   MAU and its helper use separate paths and identities.
4. Verify the active extension with `systemextensionsctl list`. Watch LuLu
   decisions with `log stream --level debug --predicate 'subsystem BEGINSWITH "com.objective-see.lulu"'`.
   Test each app with a scratch local file. Save, edit, close and reopen it.
   Check About for the license. Correlate blocked attempts with process names
   and destinations. A quiet trace cannot prove blocking. Run
   `"/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app/Contents/MacOS/msupdate" --list`
   and check Tailscale connectivity again.

## Undo

Remove only these five rules or restore the previous export. For full removal,
uninstall through LuLu while it is still installed, then revert the host change
and switch again. Home Manager can leave defaults behind. To restore this
Mac's prior settings, quit Office and run

```sh
defaults write com.microsoft.office DiagnosticDataTypePreference -string BasicDiagnosticData
defaults write com.microsoft.office ConnectedOfficeExperiencesPreference -bool true
defaults write com.microsoft.office OptionalConnectedExperiencesPreference -bool true
defaults write com.microsoft.office OfficeExperiencesAnalyzingContentPreference -bool true
defaults write com.microsoft.office OfficeExperiencesDownloadingContentPreference -bool true
```
