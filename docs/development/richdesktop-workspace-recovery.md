# Recover a RichDesktop workspace library

For compact icons, parked windows, app relaunches and Desktop links, first read
[How RichDesktop works](../../richos/tools/richdesktop/README.md). Use this procedure only for the workspace library.

RichDesktop keeps named workspaces, views and bookmarks in
`~/Library/Application Support/RichDesktop/Workspaces.json`. Plain bookmarks
and existing layouts can still be edited in the earlier format. Linking
windows on Desktop needs no library upgrade. The first save that requires
the new format asks for permission and verifies a private copy of the old
library in the same folder, named `Workspaces.before-docking.json`.

If a save fails, keep the error open while correcting space or permissions
and choose Retry. If the file changed elsewhere, cancel and reopen RichDesktop
to see those changes before editing again. For an unreadable library, keep
the file and try a compatible build first. Use Retry Opening Workspaces in
the RichDesktop menu after correcting a read problem.

## Return to the earlier library

1. Quit RichDesktop. Keep it stopped while replacing files. If another copy
   starts automatically, quit that copy too.
2. In Finder use Go to Folder to open the folder above. Make a separate,
   private copy of the entire folder. It can contain sensitive references.
3. Move the current `Workspaces.json` somewhere safe. Copy the verified
   pre-upgrade file into its place and name that copy `Workspaces.json`.
   Leave the original backup intact. If the backup is missing or damaged,
   use a known good personal backup. Never change a version number by hand.
4. Start RichDesktop and check Saved Views. This returns to the point of
   upgrade. To recover subsequent edits, quit again, keep any intervening
   changes separately and restore the newer file with a compatible build.
   RichDesktop does not merge two histories.

If a later upgrade finds a different backup, keep that backup separately
and move it out of the folder with RichDesktop stopped. Retry the upgrade
to create a fresh verified copy. Resting Desktop links are checked
independently against still-open windows. Replacing a library cannot
recreate closed work or unsaved document contents.
