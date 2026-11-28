# Dedicated Codex chat connections

Each task gets a fresh pair of journals. A RichOS app handoff belongs to the
conversation where Rich or Stu created it. A terminal handoff belongs to the
terminal project's lead, across session restarts. Codex starts one persisted chat for that handoff and
gets the original task, source and connection in its initial prompt. Follow-ups
use that same connection.

Codex can start a connection independently and save messages before RichOS
opens. Run `connect` from the work's project directory. RichOS resolves that
directory against the company registry, including Git worktrees whose common
repository is registered, then finds or creates that company's Codex
conversation. Work without a registered project stays queued. Opening a
different company or conversation leaves the connection's owner unchanged.

The CLI is `richos/engine/scripts/codex-channel.sh`. The app hands Rich and
Stu the packaged runtime command. Terminal Rich receives the
`codex-connection` instructions at SessionStart. RichOS adds a managed
reference to the user's Codex instructions on launch so new Codex chats can
find the installed helper.

```sh
connect --text 'Original user request' --provenance 'Transcript/source reference'
connect --terminal --text 'Original user request' --provenance 'Transcript/source reference'
takeover --terminal --locator CONNECTION
dispatch --locator CONNECTION
resume --locator CONNECTION
send --locator CONNECTION --id RECORDED_UNIQUE_ID --text 'Message'
send --terminal --locator CONNECTION --id RECORDED_UNIQUE_ID --text 'Reply'
read --locator CONNECTION
read --locator CONNECTION --direction to-rich
```

Dispatch records the Codex session as it starts. For follow-ups, send saves
the message. A dispatched chat also returns its resume command. Resume drains
pending messages and records the position after a successful turn. If the
initial launch outcome is uncertain, recover the existing chat by its
locator in the transcript. Messages require a recorded ID. Read sent history and retry an
uncertain send with the same ID, text and reply-to. A different message needs
a new ID. Saved replies wait for Codex's next read. The terminal watch prints
framed replies once across terminal restarts. Rich's terminal watches its own
project and session pairs plus the direct company pairs in the same coordination
root. It watches independently started chats once their owner is this terminal.

With the user's authorization, the terminal can take over an independently
started Codex chat, whether queued or already bound to an app conversation.
Takeover keeps the locator and both journals. The terminal can send through the
same pair and Codex picks up the reply on its next read. The app stops delivering
reports and refuses replies on that pair. Running takeover again from the owning
terminal is safe. A pair owned by another terminal project stays with that project.

```
legacy-target.json                       # owner of the conventional legacy channels
connections/COMPANY/CHAT/CONNECTION/
connections/_terminal/SESSION/CONNECTION/
connections/_automatic/codex/CONNECTION/ # independently initiated pair
  connection.json
  to-rich.jsonl
  to-codex.jsonl
```

The app binds pending connections to the ledger conversation before delivering
any message. Each pending locator retains its own binding so it still works
through retries and app restarts. Direct app connections keep their existing
ledger IDs. The source journals retain complete synced frames. A busy or
damaged journal holds its own channel. The app saves a Stu inbox receipt before
its advisory cursor. Replaying a cursor is idempotent against inbox history.
Both review watchers use the same framed READY reader and deliver review results
on the originating pair. The terminal review watcher uses the same connections
as the terminal notification watcher and checks its configured repositories.
The first eligible watcher to schedule a company review claims it in the
connection. The same watcher can retry it after a restart, while the other
watcher leaves that review to its owner. Both watchers reuse an existing
hold notice for the same READY and continue reading the connection.

An upgrade preserves the old Markdown files and saved spool. The conventional
`rich-codex` and `rich-codex-questions` channels belong to the company that
registered the RichOS repository. If the first cutover filed their Codex
conversation under the company that was open, the upgrade moves the original
thread and its pairs to the repository's registered company. Inbox receipts
and cursors keep their identities and previously issued locators still resolve.
Rich and Stu keep their saved native sessions and transcript paths. The
continuity store records the move and retains its original journal entries.
If a repair cannot finish during startup, other conversations remain usable.
The app holds delivery for the affected conversation and retries at the next launch.
On the first start with the new app cursor, the watcher
starts at the end of each existing incoming Markdown file. Subsequent appends
use a separate live spool and deterministic receipt IDs. Archive contents and
migration notices stay available on disk without waking Stu. The old outgoing
file contains the migration handoff. Reconcile an unfinished task with its
original request and current owner before resending it on a dedicated pair.

RichDoctor includes the watcher's last routing state in its Configuration
collection. It reads the bounded `engine-state/codex-watch/health.json`
snapshot and reports its timestamp, deferred routing state, held source count
and any recorded company repair or terminal handover outcome. The last takeover
outcome and timestamp are saved in `terminal-handover-health.json` in the
coordination root, then included in the app's next watcher health snapshot.
The local `host-child.log` contains
watcher errors. Startup logs record a successful or held company repair.
For terminal delivery, the monitor output includes the connection locator and
message ID. An unreadable journal emits a held-source diagnostic to the monitor's
stderr and the next poll retries it.
