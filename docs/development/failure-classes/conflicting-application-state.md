# Conflicting application state

A delayed response, an older window or a restarted process can hold a different
answer from the component that owns the operation. A chat switch during speech
and a company added while another writer holds an old list exposed this class.

## Six release conditions

| Guarantee | Who decides | Evidence to collect |
| --- | --- | --- |
| No silent input loss | The draft owns unsent text until durable acceptance. The recognizer accounts for every admitted fragment. | Refuse a send, interrupt recognition and restart with typed drafts. Restore the text or tell the person exactly what failed and what to do. Never submit half an instruction. |
| No wrong destination | The company and chat bound to the operation at its start | Pause delivery in A, switch to B, then finish. Check both ledgers, both views and the bytes of sent files. Repeat in reverse. Ambiguous input stays unsent. |
| No unintended duplicate execution | The durable intake record and its delivery outcome | Hold acceptance, switch away and back, then reopen. Count provider requests and recorded turns by operation. Each accepted action runs once. A refusal runs zero times. |
| No stale overwrite | The latest committed record at the writer | Interleave tool and window company additions, a repository connection and an instructions edit from another writer. Reload from disk. Preserve both changes or refuse visibly with the user's edit intact. |
| Work shown matches work running | Native turn and process ownership | Reopen during two replies. Check status and Stop in each chat. Quit and update after a completed command with a live helper, then during genuine work. Only genuine work should hold them. |
| Microphone off means capture stopped | Native capture session and device lifetime | Switch and close during capture and during Start. Check actual device release, no delayed reopening and no audio accepted after closure. Reopen with work still running. |

Unsent attachments may disappear on close, quit or update. They require no warning and never hold an update. Typed drafts must survive.

## Combined test

Use the same signed candidate in the test VM with real providers. Keep two
companies with distinguishable chats and simultaneous replies. Start Talk in A.
Hold the final recognition result, switch to B and immediately close the window.
Let recognition finish and reopen. Verify one complete A instruction, no B
instruction, correct pending work and a closed microphone. Repeat with the
companies reversed. Separately hold Start until after close. Disconnect the
recognizer with the final fragment missing and check for a visible failure
without partial execution. Include a successful complete utterance as a control.

For each failure keep the build identity, provider version, operation sequence,
seed when applicable and observed counts. Keep recordings and identifying traces
private. Replay the sequence before a fix and again on the combined candidate.
A mock cannot prove physical device release or the shape of a provider process.

Follow targeted checks with a full working day of realistic use on that same
candidate, including an update from an earlier build, restarts and recovery.
Record which scenarios ran and which remain unverified. A new candidate needs
its own combined evidence. A defect present in the preceding version still
counts against these conditions.
