# Chats, companies and the job on the Mac: what the Mac gives the phone

**For:** the two RichConnect apps (`richos/mobile/native-android`, `richos/mobile/native-ios`).
**Designs:** round 174 (your chats on the phone) and round 172, version B (a job on the Mac, seen,
approved and stopped from the phone), with round 173's three ways to say yes.
**Mac half:** `richos/app/src-tauri/src/phone/` (`chats.rs`, `jobs.rs`, `previews.rs`, `routes.rs`,
`bridge.rs`) and `richos/app/native/vision/Panel.m`.
**Examples both apps must pass:** `richos/mobile/conformance/vectors/chats-and-jobs.json`.

This extends the one phone channel described in [`phone-channel.md`](phone-channel.md). There is no
new route, no second connection and nothing the phone asks for in a loop: everything below rides
`POST /api/messages`, `GET /api/messages` and the stream of `GET /api/events` that is already open.
The RichConnect service in the cloud is unchanged.

## 1. What a phone may assume

Three names in `capabilities` (in every `hello` and in the pairing answer). A phone offers a
control only where the Mac names the capability behind it.

| Capability | What it promises |
|---|---|
| `chats` | `companies` and `chats` in the `hello`, the `chats` frame, `kind:"new_chat"`, `company_id` on a voice note and on an attachments commit, `recent=` on the stream |
| `jobs` | `job` in the `hello`, the `job` frame, `kind:"okay"`, `kind:"job_stop"` |
| `file-previews` | a file row whose `file` has `preview: true` has a small picture |

**An older RichOS** names none of them and sends none of it. The list shows the `threads` it has,
New chat is not offered and the sentence is today's "This Mac needs a newer RichOS app."

**An older phone app** keeps working with this Mac. It reads `threads` as before (unchanged), ignores
the keys and frames it does not know (`chats`, `job`, `recent` are new event names; both shipped apps
drop an unknown event) and sends every message with the id of its chat, as both shipped apps do.

## 2. A message goes to the chat the person chose and nowhere else

A text message that names no chat used to go to whichever chat was open on the Mac. It is now
refused. The refusal is final for that message, which is sent nowhere:

```
422 {"accepted":false,"retry":false,"reason":"Choose a chat first. Your message is still on your phone."}
```

Voice notes and attachment commits already required a chat. Reading is unchanged: `GET /api/events`
without `thread_id` still answers for the Mac's current chat, which first-run pairing relies on.

## 3. The companies and the chats

In every `hello`, beside `threads`:

```json
"companies": [ {"id":"north","name":"Northwind"}, {"id":"lumen","name":"Lumen & Oak"} ],
"chats": [ {
  "id":"thr_lease", "title":"Lease renewal", "titled":true,
  "company_id":"lumen", "company":"Lumen & Oak",
  "last_at":"2026-12-29T15:10:00.000Z",
  "state":"needs_you", "questions":1,
  "pinned":false, "archived":false, "later_until":null,
  "last_words":"Which unit is it, 4B or 4C?"
} ]
```

- **`companies`** is the Mac's sidebar in its order, including companies without a chat.
- **`chats`** is every chat. `company_id` is `null` for a chat without a company ("No company"; it
  gets no new chats).
- **`state`** is the Mac's own word: `needs_you`, `stopped`, `paused`, `working`, `back`, `new` or
  `null`, decided in the order the sidebar decides it. `questions` counts open questions.
- **`titled`** is `false` until the Mac or the person has named the chat. Show "New chat" until a
  frame brings `titled: true`; then the title changes in place.
- **`archived`** and **`later_until`** (put off for later, until then): not in the list, found by search.
- **`last_words`** is one line of the last message, at most 140 characters, for the newest 100
  chats. An archived chat keeps its line only while the Mac still has it cached for that
  message. Otherwise the field is `null`.
- **The list's order is the phone's:** `needs_you` first, then `pinned`, then newest `last_at`.

Replace both from each `hello`; never merge across one.

**When one of these changes** the open stream carries a `chats` frame with only what changed:

```
event: chats
data: {"chats":[ …entries that are new or different… ],"gone":["thr_…"],"companies":[ … ]}
```

Replace each entry by `id`, remove every id in `gone`, replace the companies when the key is there
(it is absent when they did not change). The frame takes no cursor of its own; a
phone that reconnects with its last position is sent the `chats` and `job` frames of that position
again. Applying one twice is harmless. The Mac sends it from
the same observer that redraws its own sidebar, so nothing is polled on either side.

**Read on one, read on the other.** Phone to Mac is today's request: `POST /api/pair` with
`{"seen_reply":{"thread":…,"id":…}}` when a reply is on screen. Mac to phone: the chat's entry in the
next `chats` frame no longer says `new`.

## 4. The newest chats' messages, once

Add `recent=<n>` (at most 20) to the stream request. Only behind a `hello`, the
Mac sends one frame for each of the `n` newest chats other than the one the `hello` carries, leaving
out archived and put-off chats:

```
event: recent
data: {"thread_id":"thr_catalog","messages":[ …the last 30 rows… ],"more":true}
```

Rows have the shape of every message row. The answer Rich is still writing says `complete:false` and
`state:"streaming"`, here as in the `hello` and the backfill, with the words so far; a text a tool call
has closed says `true` and so does every text once the turn has ended, however it ended. A phone never
keeps such a page as the finished answer: it asks again when the chat's entry changes.

`more` says older messages exist; they come from the
backfill (`GET /api/events?thread_id=…&before=…&limit=…`), as does a chat that is not on the phone.
A reconnection answered with its tail sends none of this again. Leave `recent` out when the phone
already holds them.

### The open chat

Include `hello_limit=100` in the signed stream URL on every connection, including reconnects.
For example, `GET /api/events?thread_id=thr_catalog&hello_limit=100&since=412` before adding
`auth`. No capability check is needed. Older Macs ignore this parameter. Without it the Mac
continues to send the full conversation in a `hello` for older phones.

When the answer is a `hello`, the Mac sends the newest 100 rows of the open chat (or all
if fewer), oldest first. It adds `more:true` if earlier rows exist and `more:false` otherwise.
Rows keep their original positions, words and completion marks. With 3,000 rows the first
cursor is 2,901 and `latest_cursor` is still 3,000. The stream continues from the same point
as before. A successful `since` replay still sends only the tail. Neither `recent` nor
`before` changes.

Show the saved chat until the whole frame arrives. If `more` is absent, handle the older
Mac's full answer as before. Keep showing an unfinished row in the open chat and append
its live words. A job can still be running when all 100 rows are complete.

Keep older saved rows for a reading place only where the pages overlap. Never join across
a gap. Load earlier rows on scrolling back or to restore a saved place, using
`before` with the first retained **page** cursor. A live event ID counts across chats
and cannot serve as that cursor, even after 100 more rows arrive.

## 5. Starting a chat

Company, first message and the phone's own message id in one request:

```json
POST /api/messages
{"client_id":"01J…","kind":"new_chat","company_id":"lumen","text":"Draft the lease reply","sent_at":"…"}
→ 200 {"message_id":"…","cursor":1,"thread_id":"thr_…","accepted_at":"…","duplicate":false}
```

- The Mac creates the chat and answers with its id. **The same bytes again make no second chat:**
  the answer is the first one with `"duplicate": true`.
- **An unknown company is refused, never replaced by another:** `422`, `retry: false`, "This company
  is not on your Mac. Your message is still on your phone." No `company_id`: `422`, "Choose a company
  first. Your message is still on your phone."
- The first message may be a voice note or files: send `company_id` in place of `thread_id` (in the
  query of the voice note, in the body of the attachments commit). Naming both is refused.
- What the Mac shows does not change: the chat appears in its sidebar and is not opened.
- A Mac without `chats` does not know the kind and answers the flat `404`. Never send it there.

## 6. The job on the Mac

One job runs on a Mac at a time. The `hello` carries it as `job` (`null` when there is none; the last
one stays until the next begins, so its end is not lost). Every change arrives on the open stream:

```
event: job
data: {"thread_id":"thr_catalog","job":{
  "id":"…","thread_id":"thr_catalog","company":"Northwind",
  "state":"waiting","question":null,
  "okay":{ … }|null, "answered":{ … }|null,
  "changed_at":"2026-12-29T15:12:00.000Z"}}
```

The line and the card belong to the chat of `thread_id`. In the list that chat says `needs_you`
while the job waits for the person (an okay or Rich's question) and Working otherwise, through its
own `chats` entry.

| `state` | The line |
|---|---|
| `starting` | Starting on your Mac… |
| `waiting` | the okay card; scrolled away: "Rich needs your okay" with Show |
| `working` | Rich is working on your Mac |
| `paused` | Rich paused. Someone is using your Mac; only the Mac offers Continue |
| `question` | Rich needs your answer (`question` holds his words) |
| `second_okay` | the second okay card |
| `done` | Done on your Mac, until his report is there |
| `stopped` | Stopped. Your Mac is yours again. |

"No word from your Mac" is the phone's own, shown when the connection is down while the last state
was one of the running ones.

### The okay

`okay` is the card that is open on the Mac, in the Mac's own words:

```json
"okay": {
  "id":"0b6c1e52-…", "kind":"first",
  "title":"Let Rich use your Mac for this job?",
  "rows":[["Company","Northwind"],["The job","…"],["Apps","Safari, Mail"],["Goes to","…"]],
  "foot":"…",
  "choices":[
    {"id":"once","label":"Allow once","covers":"This job only"},
    {"id":"time","label":"Allow all for the next 2 hours","covers":"Every job until 5:12 PM",
     "length":2,"unit":"hours","minutes":{"min":1,"max":99},"hours":{"min":1,"max":24}},
    {"id":"always","label":"Always allow","covers":"Every job, until you end it in Settings"},
    {"id":"cancel","label":"Cancel"}],
  "preview":false }
```

- `kind` is `first` (the three ways), `app` (another app after "Allow once": Allow once or Cancel) or
  `second` (send, buy, pay, delete for good: Cancel or its one button, which the Mac names).
- `foot` of a `first` or `app` card ends with "You can stop me from here." where the card on the Mac
  names the pointer and Esc. The Mac writes both; show it as given.
- Draw the choices as given. For `time` the person may change `length` and `unit` inside the limits
  given; the phone then writes its own label and "until" from them and always sends the `length` and
  `unit` it showed. The time last chosen, on either side, is the one offered next. When the time is
  changed on the Mac's card, that card closes unanswered and a new one opens with a new id.
- `preview: true` (the second okay): the picture of the Mac's window is at
  `GET /api/messages?kind=file&file_id=okay_<id>&thread_id=<chat>&preview=1`, while that card is open.

**The meaning is the Mac's.** `once`: this job only. `time` and `always`: every later job and every
app it needs, for every company on this Mac, until the time is over or the person ends it in Settings
on the Mac. The second okay and whatever always asks on the Mac ask here too; the Mac decides when a
card is needed. The phone only ever shows the card the Mac has open.

Answer it by its id:

```json
POST /api/messages
{"client_id":"01J…","thread_id":"thr_catalog","kind":"okay","okay_id":"0b6c1e52-…","answer":"time","length":45,"unit":"minutes"}
→ 200 {"message_id":"…","thread_id":"…","okay_id":"…","answered":{"okay_id":"…","answer":"time","by":"phone","at":"…"},"job":{…}}
```

`answer` is the `id` of a choice: `once`, `time`, `always`, `yes` or `cancel`.

- **The first answer counts,** on the Mac or on the phone. The answer is a press on the Mac's own
  card, so there is one decision. `job.answered` then names the card, the answer and who gave it
  (`mac` or `phone`); when it names the card the phone shows, close that card to its one row.
- **`409` is final** (`retry: false`). With `answered`: it was answered before. It says by whom. Without:
  that card is not the one on the Mac any more. **Nothing was approved.** A card whose contents
  changed is a new card with a new id, so an old card approves nothing that has changed since.
- No receipt is kept: the same press sent again is answered `409` with who answered.
- Cancel on the second okay skips that action and the job goes on. Cancel on the first ends the job.
- `422`: a field outside the choices or the limits.

### Stop

```json
POST /api/messages
{"client_id":"01J…","thread_id":"thr_catalog","kind":"job_stop","job_id":"…"}
→ 200 {"message_id":"…","thread_id":"…","stopped":true,"job":{…}}
```

This is the Mac's own Stop, as its button and Esc twice give it, for the job the phone shows:
`job_id` names it. Say
"Stopped" only on `stopped: true` or on a `job` frame with state `stopped`; until then the line says
"Stopping…". `stopped: false` means the stop is sent and the Mac has not let go within five seconds.
`409`: that job is over or is not the one on the Mac (`job` says what is there now); a press kept
while the phone was away never stops a later job. Without a connection, keep the press and send it
first. A message that is only "Stop" goes to Rich like any message. He ends the job.

## 7. The picture of a job in the report

Rich's report carries the file card of today. A file row whose `file` has `preview: true` is a
picture that is on the Mac: its small JPEG (no side over 640 px) is at the file's own request with
`preview=1`,

```
GET /api/messages?kind=file&file_id=<id>&thread_id=<chat>&preview=1   → 200 image/jpeg
```

Fetch it when the row arrives and keep it. The full file comes from the same request without
`preview`, when the card is pressed, with the ring and the count of today.

## 8. Being told of an open okay

When an okay opens, the paired phone is told the way it is told of a question from Rich, also when the
app is closed: the same queue on the Mac and the same call to the notification service. Its event
reference is the okay's id. Opening it opens the chat of the job. There is no new kind of
notification.

## 9. What is not here

Creating a company, renaming, pinning and archiving stay on the Mac. Continue after someone took the
pointer is offered only by the Mac. Sharing into RichConnect naming a company and chat is the phone's
own screen and needs nothing more from the Mac than section 5.
