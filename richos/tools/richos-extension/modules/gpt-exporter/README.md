# GPT Exporter module

RichOS Helper 1.2.0 integrates GPT Exporter 2.4.4 for manual Current Chat,
New/Updated and All exports. The exporter stages successful fetches in
IndexedDB and uses Chrome alarms to resume scheduled waits. Requests start
at 6.1 seconds apart. Rate limits honour Retry-After and persist their
cooldown across worker restarts. The panel shows listing counts, the current
operation and the next scheduled attempt.

Use Pause to keep progress for later. End & Export saves the fetched
conversations as one ZIP. Export Remaining continues with unprocessed
conversations before retrying earlier exceptions. Large exports use one ZIP.
Skipped conversations appear in `000_EXCEPTIONS.json`, first in the archive
when there are exported files. Cancel discards staged progress and keeps
downloaded files. Closing the panel leaves the export running.

Enable ChatGPT access from the panel. A run uses its selected ChatGPT tab
and verifies account and workspace before reusing a checkpoint. If the
original tab has closed, reopen ChatGPT and choose Resume. A completed
download enters export history once Chrome confirms the save. A retry can
reuse a completed output receipt while the file exists.

`controller.js` routes trusted Helper messages. `runtime.js` runs jobs through
the scheduler in `lib/export-job.js`. `jobs.js` upgrades old cached responses
and download receipts in the same database. A Helper 1.1 Current Chat job
that stopped before fetching a conversation has no saved chat ID and must
be started again from its original chat.

The core offscreen host manages the shared recorder document. Export
packaging runs in a dedicated worker that reads staged conversations in
batches. If recorder recovery resets the document during a save, the panel
shows the error and lets the user retry. Recording retains control of the
extension badge and notifications.

## Standalone source and migration

`UPSTREAM.json` pins source provenance and exact unchanged file hashes. The
standalone repository owns formatter and library changes; refresh these files
from a reviewed upstream commit rather than editing divergent copies. Preserve
both this module's MIT license and the Helper's AGPL license.

Chrome gives each extension separate storage. Existing Helper recordings and
settings retain their keys. A fresh installation starts with empty export history.
Its panel exports/imports a JSON settings/history migration file. To prepare a
file from the old standalone extension, open its service-worker DevTools and run:

```javascript
chrome.storage.local.get(['gpt_exporter_settings', 'gpt_exporter_sync_data'])
  .then(data => copy(JSON.stringify(data, null, 2)))
```

Save the clipboard as a JSON file and import it through the Helper export panel.
Import replaces exporter settings/history only. It cannot repair incorrectly
acknowledged history from older exporter releases. Re-export missing files with
Current or All or clear exporter history before using New/Updated.

## Diagnostics and verification

The exporter panel's Log and status card show the latest job stage, request
pacing, cooldown, skipped count and bounded job events. Support can use
those details in a Bust a bug report. The extension stores them locally
and the diagnostic events omit chat bodies and credentials. The listing
audit and downloadable exceptions report can include conversation metadata.

`bash richos/app/scripts/extension-gpt-exporter.test.sh` covers routed
workflows, retries, pause and continuation, permission and account
boundaries, stored checkpoint migration and ZIP compression. Use
`npm test` from the extension directory for the shared recorder and product
version checks. Run browser verification in the signed test VM. A synthetic
browser export cannot verify the live signed-in ChatGPT backend or a real
two-party call.
