---
name: codex-connection
description: Hand a new task from the Rich terminal session to Codex, take over an independently started Codex chat or follow up through its dedicated connection.
---

For a new authorized Codex task, run `bash "$CLAUDE_PLUGIN_ROOT/scripts/codex-channel.sh" connect --terminal --text ORIGINAL_TASK --provenance ORIGINAL_SOURCE` once. Use the exact original words and their source. Save the returned locator with the task.

From the work's directory, run `bash "$CLAUDE_PLUGIN_ROOT/scripts/codex-channel.sh" dispatch --locator LOCATOR` as its own Bash call with the literal locator just returned. The handoff starts one Codex chat. Use ordinary background command controls for longer work. If a dispatch is uncertain, recover its existing chat using the locator in its transcript. Follow-ups use the same locator.

The terminal's Codex watch reports replies in this project, including after Rich restarts. It also reports every chat started in Codex that no one owns yet. Such a notice says so: replying to that chat or having it reviewed needs the takeover below. To send a follow-up, call the helper with `send --terminal --locator LOCATOR --id MESSAGE_ID --text TEXT` and use `--reply-to` with the message ID when replying. To reconcile an uncertain send, read the channel and retry the same ID, text and reply-to. Use a new ID only for a new message. If send returns a resume_command, run it in the background to continue that exact Codex chat.

When the user authorizes taking over a chat started in Codex, use `bash "$CLAUDE_PLUGIN_ROOT/scripts/codex-channel.sh" takeover --terminal --locator LOCATOR` with the existing `_automatic/codex` locator. The terminal becomes the owner and the app stops answering that pair. Send follow-ups on the same locator. Codex reads saved replies in its existing chat.

Keep work, Stop, review and landing controls in place. Keep old Markdown as history and verify the current owner of an unfinished legacy task before continuing it. Send new work through its dedicated connection.
