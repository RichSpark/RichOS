# Changelog

What changed in each stable version of RichOS, newest first; nightly builds are in the [nightly changelog](CHANGELOG-NIGHTLY.md).

## 1.4.1

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.4.1)

- Added RichPlace: ask Rich to plan, redesign, furnish, decorate or film a place, such as a room, a home or an office, from plans, photos, measurements or a description; he asks what he needs to know at the start, his team does the rest and you get the files in the same chat when it is ready; a film can take most of a day
- Added generated pictures for RichPlace if Codex on your Mac is signed in to ChatGPT; Rich asks at the start which of your plans and photos may go to OpenAI for them
- Added a note in the chat when your plan and your API credits are both used up: your work is saved and goes on by itself once your plan is back or sooner if you add credits
- Added a notification on your phone when Rich needs your okay for a job on your Mac, if notifications are on in RichConnect; it says "Rich has replied." and you give the okay on the Mac
- Improved small pieces of office work, such as a payment reminder as a Word file or a short list: they are ready sooner because Stu now does them himself instead of handing them out
- Improved Hear it, which reads Rich's replies aloud on your phone: it leaves out web addresses and formatting marks and pauses between headings, list items and table cells
- Fixed Rich and your team getting stuck when your plan ran out although API credits were connected: they now carry on with the credits and go back to the plan once it is fresh again
- Fixed macOS asking for the Accessibility permission while Rich's team looked something up on the web; reading web pages now brings up that question only for a LinkedIn profile you gave Rich
- Fixed Working disappearing from a chat or New showing up early while your team was still on an everyday job or Rich was still preparing his answer; the time shown now counts from the start of the job
- Fixed Rich saying that work goes on after you had pressed Stop, when a report from before the Stop reached him late
- Fixed a chat not moving up in the sidebar when Rich replied in it
- Fixed a chat you had marked as unread on your Mac staying marked after you read it on your phone
- [technical] Added a team of 31 specialists for RichPlace: they all work on Opus at high effort and its pictures go through the newest GPT Astra model in your Codex
- [technical] Added to RichDoctor's reports how the last RichPlace drawing, picture and film went, without anything from the project
- [technical] Changed Rich's team to use Fable whenever the kind of job calls for it, without needing an exception; a lower limit in your own settings file stays in force
- [technical] Improved how soon Rich's team goes on after an automatic code review: as soon as the review is done instead of at the next check up to a minute later

## 1.4.0

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.4.0)

- Added RichVision: tell Rich in one sentence what to do on your Mac, such as filling in a form, comparing two web pages in a new document or measuring a distance on a map; after your okay he works in the apps the job needs and tells you in the chat what he did (macOS 14 or later; pictures and text from those apps go to Anthropic)
- Added a choice when Rich asks to use your Mac: allow this job only, every job for a time you set or every job always; Settings, RichVision shows what you allowed and ends it with one press
- Added a second okay before Rich sends, buys, pays for or permanently deletes anything during such a job; only an email you told him to send goes out without it, once you've allowed jobs for a time or always
- Added ways to take your Mac back during a job: touch the mouse and Rich waits until it is still; click or press a key and he pauses until you press Continue; Stop, Esc twice or telling him to stop in the same chat, also from your phone, ends the job
- Added a small window and an eye beside your pointer that show when Rich has it; the window shrinks to a thin bar you can drag
- Added pictures from jobs on your Mac: ask for screenshots of an app's window and Rich saves them in Pictures/RichVision and lists them in the Output panel
- Added Show me: ask Rich where a RichOS setting is, press Show me and RichOS takes you there and points at it; on your phone Rich tells you where to find it on your Mac
- Added marks on pictures you send from your Mac: ask where a button or a clause is and Rich's answer shows your picture with the exact words marked
- Added checking a contract against your calls: send a picture of a passage, ask whether it matches what you agreed and Rich answers with the words from the call, which you can play
- Added RichMeet video calls: ask Rich to host a call for you and up to two guests, now or at a set time; he gives you one link that opens in their browser and opens your side when you want to start
- Added an opening your RichMeet guests see while they wait, such as a short title and note, a picture or a silent video, for everyone or for one guest
- Added inviting your RichMeet guests through your Outlook calendar if you let Rich manage its events; otherwise he gives you the link to send yourself
- Added asking Rich which RichMeet calls are coming up and having him move, rename or cancel one or change its guests or opening; the link stays the same and if the call is also in your calendar, one press on a card changes both whenever Rich can change the event
- Added cards for the files you attach: your messages, older ones included, show your pictures and the name and size of other files instead of long folder paths; click a card to open the file; pictures you add with the + button also show a small preview before you send
- Added Look at it on every picture you attach, to check it before you send, with a note that Send shares it with Anthropic
- Added the name of the silent microphone when Talk to Rich hears nothing, with a button to use another connected one; RichScribe, RichCleaner, Bust a bug and the RichBrief recording panel name it too
- Added dragging tabs in RichFiles into the order you want; when many are open, the mouse wheel scrolls through them and a number at each end shows how many are out of sight
- Changed Rich's replies to be short: often just "On it!" for a task and a sentence or two for a question, with more when the situation needs it or you ask
- Changed onboarding: before you share any links, Rich tells you what his team reads and that the text goes to Anthropic; when two sources disagree about you or your company, he shows you both versions in one question card
- Changed where RichBrief keeps events from your calendar: in RichOS's own private folder on your Mac, where Disconnect deletes them; if you had Apple Calendar connected, choose it once more in RichBrief's settings after this update
- Changed RichGlance's icon to a new one with a viewfinder
- Improved handing longer work to Rich's team: jobs such as research or fixing your website now go there right away much more often, so you can keep talking with Rich
- Improved starting a new chat: RichOS gets Rich ready while you type your first message, also while he is working in another chat, so his first answer can come sooner
- Improved connecting a calendar when Rich asks for one: once it's connected, RichOS takes you back to your conversation and Rich carries on with what you asked
- Improved the steps for connecting an API credits key in Settings, Claude accounts to say exactly what to pick in the Claude Console
- Fixed dragging files, folders and pictures into a chat, which did nothing; it also works for pictures straight from Safari or Photos
- Fixed RichOS restarting for an update in the middle of a call, a recording or RichBrief's work on your notes; starting with the next update after this one, it waits and then restarts by itself
- Fixed "Which company is this work in?" popping up as soon as you open RichOS and swallowing your first click; RichOS now asks only when you send a message or start talking with no chat open
- Fixed messages ending up in the wrong chat or back in the message box unsent, which could happen right after you opened RichOS, right after the first message in a new chat or when you switched chats during Talk to Rich
- Fixed a chat losing your half-typed message and opening at its first message when you came back to it after sending a message in a new chat
- Fixed clicks sometimes doing nothing, menus closing by themselves and the cursor jumping out of a field when the screen updated at that very moment
- Fixed Rich and his team not knowing about documents and pictures you sent in another chat of the same company, such as a price list
- Fixed answers sometimes staying hidden: the first one in a new chat until it was finished and your team's result until you clicked somewhere
- Fixed Rich sometimes answering the same question twice
- Fixed chats showing the wrong status: a chat could look finished while your team's work was still being checked, show Working while the team was waiting for your answer or lose Working and Stop after you closed and reopened RichOS's window
- Fixed question cards moving while you were answering and still offering "Retry saved answer" when Rich already had your answer
- Fixed web links in Rich's answers showing as raw text in a conversation on your Mac; once he finishes, you can click them to open the page
- Fixed "failed" showing in red above a right answer because one step along the way had not worked
- Fixed the files listed under Rich's answers and in the Output panel: internal files no longer show up there and files made from something you attached are no longer left out
- Fixed conversations you started before an update leaving out what it taught Rich, so you can ask for a RichMeet call there too (needs Claude Code 2.1.263 or later)
- Fixed Rich sometimes trying to deal with problems and waiting jobs that belong to another conversation or even another company
- Fixed Rich sometimes stopping at a Claude usage limit although another of your accounts still had room or he could have switched from Fable to Opus
- Fixed Rich and his team staying on Opus for up to a week after you used a quota reset Claude offered you
- Fixed RichOS not recognizing an expired Claude sign-in; it now sends you to Settings, Claude accounts to sign in again
- Fixed changes getting lost when you and Rich edited Your instructions or added companies at the same time
- Fixed RichOS holding back updates or asking before it quits because of work that had already finished and counting one assignment as two
- Fixed the microphone staying on when you closed RichOS's window during Talk to Rich while Rich was still working
- Fixed the last thing you say in Bust a bug or Request a feature getting lost when you turned off the microphone right after saying it
- Fixed RichOS asking for your microphone just to play a sound, which could happen with some headsets
- Fixed Rich saying he couldn't reach your calendar when you had never connected one or that a calendar change still needed your answer after you had given it
- Fixed RichBrief filing a call under the wrong company when you started meeting notes in a new chat or Rich's own guess came in after your choice
- Fixed Rich and his team saying they could not hear a video or recording in a chat you started before RichOS had finished setting up speech recognition
- Fixed an open RichFiles folder not showing new files, such as a download or a screenshot, until you pressed Refresh
- Fixed RichFiles freezing and then crashing in List view after you moved a file into a folder and its + button sliding out of sight when many tabs were open
- Fixed RichGlance not letting you capture password prompts, permission questions already on your screen or windows such as Spotlight and its crosshair sometimes missing over an app in full screen
- Fixed the RichConnect app showing a line of code or a long folder path in some messages and putting new pictures and files from Rich above messages you had already read
- Fixed Return and Space sometimes doing nothing on Home right after you open RichOS
- Fixed the ring standing still after the countdown when RichOS restarts for an update and macOS calling RichOS "incoming" when it asks for a permission afterward, both starting with the next update after this one
- [technical] Added to RichDoctor's reports and to what Rich looks at when you press Bust a bug: recent RichMeet actions, switches from Fable to Opus, how long RichOS took to sort your messages, whether attaching a file worked and how your latest job on the Mac went, without names, links or content
- [technical] Changed long conversations to be summarized automatically based on a 1-million-token window for Rich, Stu and their workers, unless your Claude Code settings name a different auto-compact window

## 1.3.16

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.16)

- Added connecting Microsoft Outlook or Apple Calendar in RichBrief's settings so meeting prompts, Earlier calls and reminders come from it; Apple Calendar needs macOS 14 or later and Google Calendar can't be connected directly in this version, but a Google account already in Calendar on your Mac works through Apple Calendar
- Added a choice between Read only and Read and manage events when you connect a calendar, with a note on what Rich reads, keeps on your Mac and sends, a link to RichBrief's privacy policy and Change calendar, Change access and Disconnect once it is connected
- Added asking Rich in chat what's on the calendar you connected in RichBrief's settings and, with Read and manage events, having him create an event or move, edit or cancel one once you approve a card showing the change and who will be notified
- Added a fresh approval when an event changes in your calendar before Rich makes your change and a warning when he can't tell whether a change went through
- Added inviting guests directly through Outlook or saving a new Apple Calendar event and opening it in Calendar to invite them yourself, after which RichBrief shows who still hasn't been invited
- Added a way to finish connecting Apple Calendar when RichOS reopens after you allow calendar access in System Settings
- Added automatic meeting preparation in Proactive and Quietly proactive: a dot on Earlier calls means Rich found a term that changed between calls, a dated commitment you made or an incomplete recording, with links to the calls it came from
- Added "What might blindside me?" to Earlier calls so you can ask Rich about a matched meeting and read the answer right in the meeting prompt
- Added a daily briefing under Needs you in Proactive that flags up to three of today's meetings with people outside your companies that are worth a look
- Added API credits in Settings, Claude accounts: connect a Claude Console key so Rich and your team keep working on your plan's monthly API credits instead of pausing when your plan runs out, then go back to the plan once it is fresh again
- Added a choice of whether your team moves to API credits as soon as Rich would pause it or pauses first and uses them only once your plan is used up
- Added a note in Settings, Claude accounts showing about how much the work has spent from API credits and why they stopped, such as a key Anthropic turned down or no credits left
- Changed Earlier calls to open right in the meeting prompt with your past recordings of that meeting or the reason Rich couldn't match the invitation, instead of taking you away from your work
- Improved How Rich helps so you can compare all nine behaviors and choose whether Rich prepares for meetings or gives you a daily briefing
- Improved recording warnings to show how much audio was saved and stay visible while you check what survived
- Improved call search by showing which company Rich is searching and the call page by showing the full transcript without an extra button
- Improved Outlook meeting reminders by finding call links that appear only in the invitation's online meeting details
- Fixed the saved recording disappearing from the panel after you closed the first comparison of meeting settings
- Fixed Undo covering the back button after you corrected a meeting note
- Fixed the update notice so it brings Download update into view in Settings and the button stays readable when you point to it
- [technical] Added automatic meeting preparation with Claude Fable 5.2 at low effort without changing your chat settings
- [technical] Added to RichDoctor's reports calendar connection status and timing, which calendar connections the build offers, Apple Calendar guest list status, whether API credits are on or stopped and whether Download update was in view, without account details, names or keys

## 1.3.15

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.15)

- Added a day-by-day history to Your calls in RichBrief, with filters for each company and for calls without full notes, plus the call being recorded and today's upcoming calls from your calendar
- Added searching your calls by person, company, word or date, in RichBrief and in RichOS search, with Ask Rich to put the question to Rich about one company's calls; under his answer you see how many of that company's transcripts were available, partial or missing
- Added a page for each call with its notes and transcript, where you can play a passage from the recording when its audio is available
- Added links in Rich's answers about your calls that open each dated passage he quotes, with the original and revised terms side by side when a term changed
- Added correcting a line in a call's notes yourself or by telling Rich and marking your own dated actions Done, each with Undo; the recording and transcript never change
- Added a choice of how much Rich does around your meetings, Proactive (the default), Quietly proactive or On demand, shown once after your first call's notes and kept in RichBrief's settings
- Added Earlier calls to the meeting prompt in Proactive and Quietly proactive, opening your past calls related to the meeting on your calendar
- Added a count in Proactive and Quietly proactive of today's calls with people outside your companies that have no notes because the recording prompt went unanswered, with On purpose for calls you meant to skip
- Added a heads-up between calls in Proactive when a decision in today's call replaces one from an earlier call, with both passages to check under Needs you
- Added Disconnect and Reconnect for your calendar in RichBrief's settings; Take Notes keeps working on any call without it
- Added a note on your first recording saying that recording and transcription happen on your Mac and which text goes to your AI provider
- Changed Stop on the recording panel to Finish meeting, which ends the recording in one press and leaves your call running, so Take Notes can start a new recording on the same call
- Changed a call's notes to stay in RichBrief instead of arriving in a new conversation for each call: the recording panel says Recording saved, then Notes ready with a button to open them
- Changed Ask Rich on the recording panel to take your question right there and show Rich's answer with the passages it rests on, without leaving your meeting; it answers once the call has a company and until then asks you to pick where the call goes first
- Changed RichConnect so one internet connection can set up at most 10 new Macs a day; past that, RichOS says how long until this Mac can be set up instead of asking you to try again shortly
- Changed Bust a bug, Request a feature and RichDoctor so one internet connection sends at most 10 reports and ideas a day; the rest stay saved on your Mac and go out by themselves after midnight UTC
- Improved RichBrief's disk use: once a call is transcribed, its audio is kept as one compressed copy, older recordings included
- Improved what happens when a recording or its notes fail: the panel says when recording stopped and how much was saved, Take Notes records again and Try again finishes the notes from the saved call
- Improved the names Rich gives new conversations so they keep the names, numbers and conditions that make them easy to find later; when Rich can't come up with a usable name, the conversation keeps the one taken from your first message
- Improved reports and ideas that waited on your Mac while you were offline: they now all go out as soon as you are back online instead of some waiting a few more minutes
- Improved Control-Option-S in RichDesktop: you get your windows as soon as they are in place, the zoom keeps moving when apps are slow and when every window you sweep is a compact icon on the same display they go straight into place instead of first opening at their old size
- Fixed a window RichDesktop had tucked against the edge of your screen staying stuck there when it had no icon; opening or switching to its app now brings it to the middle of the screen
- Fixed RichDesktop's compact icons disappearing when you locked or unlocked your Mac and staying hidden after an update until you showed the Desktop
- Fixed Stop sometimes saying it couldn't interrupt Rich's work and that it may finish on its own when Rich had in fact already stopped
- Fixed reply notifications in the RichConnect app being lost when Apple's or Google's notification service had an outage or a new reply came in while an earlier one was being retried; they are now retried for up to six hours
- Fixed the question asking which company your work is in staying over a company, conversation or page you had just opened and showing different counts from the sidebar
- [technical] Added to RichDoctor's reports how RichDesktop decided to bring back a window or keep an icon and how long Control-Option-S took to place your windows, without window titles or app names
- [technical] Added RichBrief's loading times to Bust a bug reports, without any call text
- [technical] Fixed RichOS's cleanup of build output in repositories connected to it removing a folder a build had started using; it now checks each one again just before removing it and keeps build output that holds a repository or files the repository tracks

## 1.3.14

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.14)

- Added RichBrief working out which of your companies a call is for when you have more than one, from the calendar invitation (your own label or category on the event, the same meeting as before, which of your addresses it went to, the people in it or a company it names): the meeting prompt says Notes go to and the company and you can pick another company or Not a company call there or on the recording panel
- Added a line above a call's notes saying which company it is filed under and why, with That's right when it was Rich's guess and Change to move the whole call, its recording, transcript and notes included, to another company or out of every company; after you change or confirm it, RichBrief says how it will file calls with those people from then on
- Added Rich filing a call the invitation did not settle when the conversation was plainly about one of your companies; otherwise RichBrief asks you once which company it was for, on its panel, under Needs you and in the RichConnect app and keeps the notes in RichBrief until you answer
- Added Your calls to RichBrief's page, listing each call with the company it was filed under and why
- Added telling Rich that a call was for another of your companies or that calls with someone always belong to one company, so he moves that call or files later calls with that person there
- Added a call with two of your companies to the other company's list in the sidebar, with buttons to open it or move it there
- Changed where a call's notes go when you have more than one company: into that meeting's own conversation in the company it is filed under, one for each recurring meeting, instead of whichever conversation was open when the call started, unless you started the recording yourself in one of its conversations
- Fixed the splash screen starting with its gold bar already partly full; it now plays its opening from the very beginning
- Fixed RichOS quitting unexpectedly when you closed its window with RichCleaner on
- Fixed My RichOS showing a dash beside RichOS and RichScribe for about 20 seconds after RichOS started and its card opening without memory figures the first time you pointed at it; while it has no reading yet it says Measuring… or Unavailable

## 1.3.13

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.13)

- Added docking windows in RichDesktop: drag a window by its title bar onto one of the edge pictures that appear on another window once your pointer rests there to put them side by side or one above the other, drag the line between them to share the space and pull a window away to undock it; it also works inside a workspace, is on unless you turn off Window docking in RichDesktop's Settings and Dock… in RichDesktop's menu does the same with the keyboard
- Added a handle above each docked group in RichDesktop: drag it to move the whole group, click it to bring the group forward or double-click it to fill the screen with the group until you choose Back to Size
- Added snapping when you drag a window by its title bar in RichDesktop with Window docking on, on the Desktop or in a view: it pulls flush with or in line with nearby windows, the screen edges, the menu bar and the Dock, also on another display and when you move docked windows by their bar
- Added resizing windows and compact icons that sit next to each other together in RichDesktop: dragging the edge they share, anywhere in the gap between them, moves every window along it, names the windows that stay connected and stops when one reaches its smallest size
- Added Undo Layout Change to RichDesktop's controls beside the Dock: pointing at it outlines where the windows will go back to and each press steps back one layout change, without touching Undo in your apps
- Added docked windows on your Desktop staying linked when RichOS or RichDesktop restarts or updates, as long as the same windows are still where you left them
- Added saving the windows on your Desktop in RichDesktop as a named layout, docked groups included, to reopen from Saved Views or RichFinder; the first such save asks before upgrading the RichDesktop data you already saved and keeps a copy of the old one
- Added Control-Option-R to RichDesktop for resizing on the Desktop or in a view: press it, then drag a window's side to change its width or height, a corner to change both or inside the window to let your first movement choose; it shows the size, snaps to nearby windows, the screen edges, the menu bar and the Dock, stops at the app's smallest size and makes the window a compact icon when you drag a little further
- Added compact windows to RichDesktop: a window made smaller than its app allows stays where it is as an icon of at least 96 by 96 points that you can drag, resize by its edge and snap to nearby windows, then open with a double-click, Return or Open Window; compact windows open normally when RichDesktop quits and turn compact again when it starts; an app you quit while its window was compact brings that window back where its icon was
- Added Control-Option-S to RichDesktop's Desktop: press it, then drag a rectangle around windows to open them together across the screen in the same left-to-right and top-to-bottom order; while you drag it names the windows you will get and afterward it says which it left out and why, such as an open dialog, full screen or an app that cannot get any smaller
- Added changing RichDesktop's keyboard shortcuts in its Settings: click one and press new keys, turn it off or put it back, with Put All Back to Defaults and Undo; it refuses keys macOS, VoiceOver or your apps already use, asks before taking another shortcut's keys and Find a project in RichOS changes the key that opens RichFinder in the RichOS window
- Added Show RichDesktop Menu to RichDesktop's Settings to reach every command even when its menu bar icon is hidden
- Added Minimized Windows to RichDesktop: press Control-Option-M or choose it in RichDesktop's menu to see every window you minimized and bring one back with a click or Return
- Added RichDesktop's version to its menu, opening an About RichDesktop window with Copy Version that is also under About in its Settings
- Added RichDesktop putting your windows back on a display when you plug it in again or wake your Mac, when you use more than one display and are on the Desktop
- Added rolling the wheel over your desktop picture to step out in RichDesktop and Step In with the pointer over a window to open that window together with any windows docked to it
- Added Ask Rich to RichBrief's recording panel: it opens the meeting's conversation in a window beside your call so you can type questions while you talk, with a reminder to keep it off shared screens
- Added catching up during a RichBrief recording: ask Rich to catch you up and he covers the last minute or up to the last 15 minutes when you say how long you were away, leading with the decision waiting for you and showing which part of the call he read and what is missing
- Added asking Rich whether you agreed to something in an earlier meeting: he answers with the exact words, the meeting's date and the time in the recording; when you are not recording, a Play from button plays that passage
- Added watching a draft during a RichBrief recording: ask Rich to watch a plain text or Markdown file for a date; when the call settles on a different one RichBrief says it has a finding and Review finding shows each change, so you can copy the corrected text or save a separate copy while your original stays as it was
- Added checking before an upcoming meeting: ask Rich, choose the event from your calendar and about ten minutes before it starts RichBrief points out the most important open promise or changed decision from earlier meetings with that company, with Draft quote to have Rich prepare a quote
- Added quotes Rich prepares from your meetings for review in the Output panel, with each line and the total checked; after you tick that you checked the recipient, prices, tax and terms you can copy the quote or save a copy; nothing is sent
- Added putting the newest version first when you search RichFinder for the last, latest or newest of something, such as "latest onboarding round": with the RichFinder box checked, a later numbered edition of the same file or a file that says it replaces an earlier one moves to the top, marked newer revision
- Added a check before you paste or drag files into a RichFiles folder that already has items with the same names: it shows both versions with which is newer or larger and lets you replace, keep both or leave out each one or all of them, combine two folders of the same name and undo the result; Paste in the toolbar is now a single button
- Added a setup to RichCleaner's own window: the first time you open it, it shows how RichCleaner works and what it still needs (RichScribe, the microphone, Accessibility and a folder), with one button that does each next step and then turns RichCleaner on
- Added a status button beside RichCleaner's name that says On, Off, Not set up, Getting ready or Needs you and opens its settings, with the same word on its row in Settings; while RichCleaner is on and missing something it needs, a line under its title bar offers the fix and its icon in the navigation rail shows a gold dot
- Added choosing when a Desktop file you describe to RichCleaner moves out of sight: while you say the note, click Move now, In 3 hours, In 1 day, In 1 week, In 1 month or Never or step through them with the Space and arrow keys; the file stays on your Desktop until then and Move it now moves it at once
- Added Still on your Desktop to RichCleaner's window, listing the files waiting to move with when each one moves, the same six choices to change it and, when a file could not move, why and what to do
- Added tapping your RichScribe key on a Desktop file you already described in RichCleaner: it says so, shows when the file moves and lets you pick another time or edit the note
- Added your words appearing in RichCleaner's panel while you say a note
- Added a close button to RichCleaner's panel once it has finished; Escape closes it too, even with another app in front; it also leaves by itself after 5 seconds (10 when something went wrong) unless your pointer rests on it
- Changed dragging a window's edge on the Desktop or in a view, unless the window is docked, so RichDesktop resizes it: it shows the size, snaps to nearby windows, the screen edges and the same width or height as a nearby window and stops at the app's smallest size, telling you to press Control-Option-R first to make the window an icon
- Changed Overview in RichDesktop to show your Desktop's windows small, which is also where stepping out from the Desktop goes: drag across a few windows to work with them together and click or roll in on a window to open it with any windows docked to it; clicking empty space or pressing Escape takes you back; the map of your workspaces is now Workspace Map… in RichDesktop's menu
- Changed RichDesktop's controls beside the Dock to stay visible when a window covers them; with no room beside the Dock they tuck in at its two ends and slide out when you point at them instead of moving into the menu bar, with a side Dock they line up along it and while you work in a view they add In This View and Update Saved View
- Changed See-through in RichDesktop's Settings to Semi-transparent: the desktop shows through without blur even under the pointer and each button turns dark or light to stand out from your desktop picture; Settings also shows when macOS Reduce Transparency keeps the controls solid
- Changed new windows that open while you work in a RichDesktop view to stay out of it instead of offering Include in This View; In This View and the menu's Open Here, Not in This View list them with the other windows open on your Desktop and adding one leaves the windows already in the view where they are
- Changed opening a saved view from Saved Views or RichDesktop's menu to leave closed windows closed instead of reopening their apps, each keeping its place marked Closed with Open Window; a saved Desktop view also puts each window exactly where you saved it when your screen has not changed
- Changed Saved Views in RichDesktop to start on the view you are in or the one you saved last, select a view as you point at it, open it when you roll the wheel in and close when you roll out, with New Workspace… at the bottom; a new workspace can now start with no windows
- Changed RichDesktop to show windows on its canvas by their app icon and name only: Window previews is gone from RichDesktop's page in RichOS, so RichDesktop no longer uses Screen Recording
- Changed updates to bring RichDesktop, RichGlance with its Capture, RichFiles and RichDoctor onto the new version even while you are using them, keeping your pinned screenshots, a RichDesktop arrangement you had not finished and the RichDoctor report you were writing; before, they could stay on the old version, also after an update put in place as you quit RichOS (from your next update on)
- Changed Rich and Stu to move onto RichOS's new engine after an update as soon as they have nothing running, carrying on the same conversation, instead of staying on the old engine until that session ended by itself
- Changed the splash screen to show its opening picture the moment the window appears and to stay until RichOS is ready to use; if starting takes longer than 30 seconds it says so and offers Restart RichOS
- Changed RichCleaner's settings to open in RichCleaner's own window, from Settings too, instead of over the RichOS window where they could run past its bottom edge; you can now change your key right there
- Changed turning RichCleaner on to turn RichScribe on too when it is off, instead of telling you to turn on RichScribe first
- Changed Stop on RichBrief's recording panel to ask Stop recording? first, so a stray click keeps the recording going
- Changed Rich not to speak his replies aloud while RichBrief is recording, even with voice on
- Improved returning from your working windows in RichDesktop to put every window back in the same order and give typing back to the window you were using
- Improved work you ask Rich to start during a recording, such as comparing options from the call with an approved plan: he can read up to 15 minutes of the call, its status shows under your request and the finished document appears in the Output panel
- Improved searching by meaning in RichFinder and in Rich's searches of your documents to answer faster when your search folders are large
- Improved Live preview in RichScribe to keep up with your latest words when More accurate and Clean up automatically are on, instead of stalling on older words or going blank
- Improved the note you say for a file in RichCleaner: names are spelled the way your RichScribe vocabulary spells them and with Clean up automatically on it is tidied up first, marked Your note, cleaned up
- Improved Open in RichCleaner for a file whose contents are in iCloud: RichCleaner starts getting them as soon as it shows the file and Open says Opening… and waits for them instead of asking you to open it again
- Improved Edit note in RichCleaner's panel to open that file's note in RichCleaner's window, ready to type
- Improved choosing a RichCleaner folder on another disk: it now names the disk your Desktop is on as the one to choose from; RichCleaner also tells you when its folder was moved or deleted, with Choose a folder
- Improved RichFiles to also take Command-X, C, V and Z for Cut, Copy, Paste and Undo when you use Windows keys and Control-X, C, V and Z when you use Mac keys
- Fixed RichBrief offering to record a call when screen recording, RichScribe or another app was only listening to the microphone; for a call that is not on your calendar it now asks only when the app is also playing sound
- Fixed Rich missing a company's meeting notes in a conversation that was already open before that company's first recording
- Fixed Allow writing assistance with Claude in Settings, RichScribe, More options not turning on when clicked; it now shows the privacy notice and turns on when you choose Continue
- Fixed Clean up automatically in RichScribe typing your words untidied whenever the tidied text ran over more than one line in most apps, including the body of a new Mail message; it now works in any app or field and keeps the line breaks
- Fixed Clean up automatically in RichScribe typing a mix of the old and new number or choice when you correct yourself out loud, such as "twenty to twenty-five, no, make that thirty"; it now types only what you settled on
- Fixed RichScribe sometimes pulling the focus away from the window you were dictating into, so your words were held back instead of typed; the focus now goes back to that window and the words land where your cursor was
- Fixed Return in RichFinder opening a result still highlighted from an earlier, shorter search instead of the top result for what you typed; pressed before the new results appear, it now waits and opens their top result
- Fixed dragging files within RichFiles onto a folder putting them in the folder you were looking at; they now go into the folder you drop them on and dropping a folder onto itself or something inside it does nothing
- Fixed a Finder alert saying RichDesktop, RichGlance Capture or another RichOS app "is not open anymore" after an update; they now reopen quietly by themselves
- Fixed Save This View in RichDesktop cutting off its note at the bottom and, with only a window or two, its Front to back list
- Fixed a window you moved or resized while working in a RichDesktop view staying that way on your Desktop after you left the view; it now goes back to where it was
- Fixed a RichDesktop view pausing when an app briefly brought one of its other windows forward while opening a new document
- Fixed SwearMeter counting swear words in the questions Codex asks you and in the choices you pick; only what you type in your answers counts and your count is worked out again
- Fixed SwearMeter's card running past the edge of the window with a long history; it now stays inside with whole months in a scrolling list and the button for earlier months stays under your pointer, scrolling to the months it adds
- Fixed the Output panel, while open, not showing a file your team saved as its work finished until you opened the panel again
- Fixed Markdown files in the Output panel and in conversations failing to open on a Mac with no app set for Markdown; they now open in your text editor
- Fixed a file shown in a conversation cutting off its name or Show in Finder when the window is narrow
- Fixed a narrow RichCleaner window showing one file's details with no way to see the list; the list now shows and a file opens over it, with All files to go back
- Fixed RichCleaner's panel showing a code such as "no-sound" when it could not take your note; it now says what happened in plain words, such as I can't hear anything, then what to do, with a button like Sound settings where one helps
- Fixed Rich's profile showing a sideways scrollbar
- Fixed RichOS sometimes repeating the same opening the next day when it starts with a different one each day and you had quit it in its first seconds
- [technical] Added to RichDoctor's reports timings for docking, snapped resizes, Control-Option-S and restarting after an update in RichDesktop, for RichFinder putting the newest version first and searching by meaning from memory and for RichFiles checking a paste or drop for items with the same names, plus each time RichBrief offered to record a call or held back and when RichCleaner saved, changed or carried out a file's move time

## 1.3.12

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.12)

- Added Clean up automatically to Settings, RichScribe, More options: what RichScribe types is tidied up as you finish, without filler words or false starts, with the corrections you make out loud applied and names spelled the way your RichFinder folders, Loro memory and vocabulary spell them; it uses Claude Code on your subscription or Codex when Claude Code is unavailable and Codex reviews are on
- Added Learn spelling corrections under Clean up automatically: when you fix a name RichScribe typed and make the same fix a second time, it spells that name your way from then on; each learned spelling can be forgotten and turning it off erases them all
- Added Original before edits… to RichScribe's menu to see what you said before automatic cleanup changed it; pressing Option with your RichScribe key puts it back in place of the cleaned-up text or you can copy it
- Added saving the regular Desktop or Overview in RichDesktop as a named place to jump back to, as you already could with a view of a workspace
- Added finding RichDesktop's workspaces and saved places in RichFinder, not only its saved views; each result says whether it is a workspace, a saved place or a saved view
- Added Stop Opening to RichDesktop while a saved view is still bringing back its windows; the windows already open stay where they are
- Added a Play button with the time, such as Play 1:23, to a saved RichDesktop view whose window shows a link to a moment in a video; it opens that moment in the app the window belongs to
- Added short notices in RichDesktop that say what just happened, such as Esc going to the app you are working in instead of RichDesktop, a view being paused or resumed or where a window you left out still is; Arrange also confirms Done, Cancel, Ungroup and moving a window into or out of a group
- Changed Vocabulary in Settings, RichScribe to keep your own spellings that work wherever you dictate, without choosing a company first; each company's spelling rules are still there to choose
- Changed More accurate in Settings, RichScribe, when Clean up automatically is on, to write down your words while you speak, with a model it downloads on a Mac with Apple silicon
- Changed RichDesktop to its new design: Overview shows each workspace as a card with its windows drawn inside and whether it is open, beside a card for the regular Desktop; inside a workspace, a bar along the top shows whether the view is saved, the windows hidden behind others and what is in the view
- Changed New Workspace, Add Windows and Save This View in RichDesktop from plain dialogs to lists that say what happens to each window, where Save This View lets you leave out any window or File Shelf item; Saved Views also shows whether each view is on screen or needs you
- Changed RichDesktop's Settings to a panel by its Settings button where each choice applies at once and every keyboard shortcut is listed; your first Overview also shows how the mouse wheel moves between views
- Changed grouping windows in RichDesktop's Arrange to make the group right away with its name ready to type beside it, instead of asking for the name first
- Changed Arrange in RichDesktop: dragging moves every selected window together and shows them moving, a window dropped into or out of a group stays where you let go, dragging a selected window's corner resizes it without changing its shape and the canvas holds still while you work
- Changed stepping out of Overview or in from the Desktop in RichDesktop to say you are at the end instead of jumping to the other one; Back and Forward say so too when there is nothing earlier or later
- Changed RichDesktop's controls beside the Dock to hide and come back with the Dock when it hides automatically
- Changed RichDesktop's controls beside the Dock to drop their names and then sit together on one side when there is not enough room and to move into the menu bar as icons when they still do not fit beside a Dock at the bottom of the screen, instead of sitting above it
- Changed RichDesktop to start quietly with RichOS even when Always on is off, so its menu and shortcuts work as soon as RichOS is open; it still closes when you quit RichOS and shows its controls beside the Dock once you first use it
- Changed RichGlance's Window capture to include a menu or submenu, a menu from the menu bar, a hover card, a tooltip, a popover, a sheet or a panel open over the window, while other apps' windows stay out
- Changed turning on Capture when RichOS is quit in RichGlance to open Login Items in System Settings by itself when macOS needs your approval; until you approve, RichGlance's page in RichOS shows Open Login Items Settings and Cancel Capture Request in place of the switch
- Changed Disk Usage in RichFiles: each folder in the picture also shows what is inside it, pointing at a block shows its size, its share of the folder and its largest item, scrolling stops at full zoom and goes into a folder only when you scroll again after a pause, the wheel works anywhere over the picture and the rest of a crowded folder gathers into one block you can explore
- Changed RichBrief's meeting prompts to show its icon larger in a column of its own, with the name RichBrief above the message instead of a small label in capitals; the card is a little wider and its buttons a little taller
- Improved Undo in RichDesktop's Arrange to step back through each change, not only the last one
- Improved a window in a saved RichDesktop view that has not come back: it says when it is opening and offers to open the original once it is found
- Improved RichDesktop's page in RichOS on a smaller screen, keeping its settings beside the description instead of stacking them
- Improved Disk Usage in RichFiles to show how much space is free on the disk as soon as it opens, while folders are still being measured
- Fixed RichOS sometimes crashing when you quit it while its voice was still loading, which made macOS report that RichOS quit unexpectedly
- Fixed RichDesktop's menu, the controls beside the Dock and its shortcuts doing nothing the first time you used them after it started by itself with Always on
- Fixed windows on RichDesktop's canvas losing their names when their card was too small to show them; a small window's name tag also shows its state, such as Opening
- Fixed RichFinder sometimes leaving out the RichDesktop workspace, saved place or saved view whose exact name you typed when many others matched; exact names now come first
- Fixed RichDesktop offering only the first of several windows that opened at once in a view and Reconnect Window listing windows already in the view
- Fixed RichGlance leaving its own editor windows and pinned pictures out of a capture, so Copy Text could not read them either; a pinned picture can now also be picked in Window capture
- Fixed RichGlance's Capture when RichOS is quit showing On when macOS had not started it and sometimes turning itself back on after you had turned it off; it now says when it could not register or start
- Fixed RichFiles leaving a drag-select box on screen when a right-click menu, another window or switching apps interrupted the drag
- Fixed RichFiles Window Gestures and RichGlance Capture showing a generic app icon in System Settings instead of RichFiles' and RichGlance's
- Fixed SwearMeter counting swear words in the work RichOS sends to Codex for you as if you had typed them; your count is worked out again without them
- Fixed work you asked Rich to do once something else happened sometimes waiting for you to write in that conversation, even though it became ready while RichOS was open
- Fixed Keep chat alive skipping a conversation where you had pressed Stop, which also stayed open in the background using memory, while something left from while RichOS was closed waited in another conversation
- Fixed the Output panel sometimes missing the files your team's finished work changed when recording them was interrupted
- [technical] Added to RichDoctor's reports timings for RichDesktop showing itself for a command, RichFiles' drag-select box and RichGlance's Window captures that include a menu or popover
- [technical] Fixed work sent to your team in a conversation stopping when RichOS could not read the record of a Codex chat connected to it
- [technical] Fixed the automatic second review of your team's work in a conversation not starting after RichOS briefly could not save which conversations were open, until you opened another one
- [technical] Fixed the automatic review of work Codex hands over never starting when the work arrived after Codex's message or a first attempt failed to start; a revised handover also no longer replaces the notes of the one before it

## 1.3.11

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.11)

- Added a pointer that tours the tools on the setup screen a new user sees first, resting on each so the line under them says what it does, to show that pointing at a tool tells you about it; a click or a key ends it at once, as does moving the mouse once it has reached the second tool
- Added parts to RichGlance's Scrolling Capture for a page too long for one picture: Continue carries on as part 2 from exactly where part 1 ended and you copy, save or edit each part on its own; one picture can also be several times longer than before
- Added a choice in RichGlance's Scrolling Capture result between The page only and Everything selected when part of the area, such as a side bar, stood still while the page scrolled
- Changed the setup screen a new user sees first to show the eight tools that come with RichOS instead of five, adding RichDesktop, RichGlance and RichPass, with new descriptions for every tool; Rich's card about the tools while he reads up on you lists the new ones too
- Changed RichGlance's capture bar to show its keys: Space for Region, Window or Display, T for the delay, P for the pointer and esc to cancel, with the delay as buttons instead of a menu; the bar goes away once you start selecting
- Changed the bar after you select an area in RichGlance: its top line says what Return will do, with Starts on, Delay and Pointer beside it; Copy Image, Open in Editor, Save PNG…, Pin to Screen and Scrolling Capture… show their keys, Space moves the gold highlight to the next button and Return runs it
- Changed Scrolling Capture… in RichGlance: the four ways open as a list that says what each does, with arrows on the selected area to start one; while it runs, a bar by the area says what is happening, with Stop and Cancel beside it; macOS's permission to scroll is asked on that bar too, carrying on by itself once you allow it; the result opens with a preview, Copy Image, Open in Editor, Save PNG… and Capture Again
- Fixed RichGlance's Scrolling Capture ending on ordinary web pages in Safari and Chrome with "could not be stitched" and no picture; Auto Scroll now scrolls the page, a capture starts on any area you select and it always ends in a picture, without the row lit up under the pointer or bits of the scroll bar
- Fixed RichDesktop showing a generic app icon instead of its own in Login Items and Finder
- [technical] Added to RichDoctor's reports how the pointer tour on a new user's setup screen ended, without anything you typed

## 1.3.10

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.10)

- Added RichDesktop, a window organizer that comes with RichOS: put the windows of the apps you already use on one canvas, gather them into workspaces once you allow it in macOS and drag across a few to bring them up at full size; open it from RichDesktop on the bar on the left, View, Open RichDesktop or Control-Option-Space in any app
- Added saving the windows in front of you in RichDesktop as a named view with Option-Command-S and bringing it back with Option-Space or by searching for its name in RichFinder; a RichOS window comes back on its conversation and what was open in its Output panel and a RichFiles window on its folders
- Added Always on and Start at login to RichDesktop's page in RichOS, beside its other settings; with Always on, RichDesktop starts with RichOS and keeps running after you quit RichOS, otherwise it runs only once you open it and closes with RichOS
- Added sorting by Date created in RichFiles; the sort menu lists it under Date modified and now marks the current sort with a dot instead of a check mark
- Changed RichFiles to select files you paste or drop and scroll to them in the pane they land in; dropping files on a pane also makes it the active one
- Improved RichFiles' toolbar buttons to show their names about a third of a second after you rest the pointer on them, now also for New, Paste, This Folder, Tools, File view and the sort button
- Fixed the sort button in RichFiles needing a second click to open right after you clicked a file, a folder or empty space
- [technical] Added letting Rich in Claude Code in Terminal take over a Codex chat you started yourself when you ask him to; from then on only Terminal answers and reviews it and the Codex chat in the app stops getting its messages
- [technical] Added to RichDoctor's reports timings for RichDesktop, for RichFiles selecting pasted or dropped files and for its toolbar tooltips; they also note how the last handover of a Codex chat to Terminal went
- [technical] Fixed a video recorded from Settings having no picture on a Mac that cannot use its hardware video encoder, such as a virtual Mac; it is now saved as a WebM file

## 1.3.9

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.9)

- Changed RichFiles' right-click menu to open right where you click instead of beside the item's name; near the right edge of the screen it stays under the pointer instead of jumping to its left
- Improved how quickly the sidebar updates when you have hundreds of conversations
- Fixed Forward Delete on your Mac desktop sometimes leaving the selected item where it was instead of moving it to the Trash, for example a folder you had just made and named
- Fixed Forward Delete erasing the name of a folder you just made on your Mac desktop with Shift-Command-N or File, New Folder instead of moving the folder to the Trash, including when your menu bar hides automatically or you use a keyboard layout such as Dvorak
- Fixed Delete and Forward Delete not working normally in Spotlight or a similar search box opened while an item on your Mac desktop was selected
- Fixed Delete doing nothing in the name box of a new folder you made with your Mac desktop's right-click menu
- Fixed double-clicking a folder on your Mac desktop sometimes opening an older folder of the same name from the Trash in RichFiles
- Fixed Keep chat alive skipping a conversation while something left from while RichOS was closed was still waiting in another conversation; idle conversations also stayed open in the background then, using memory
- Fixed a report or job handed to your team waiting until you next wrote in that conversation when the team's connection dropped during delivery; it is now delivered again by itself
- Fixed work left from while RichOS was closed not carrying on when you wrote in that conversation, after an entry in RichOS's conversation history was damaged
- Fixed work you asked Rich to do once something else happened sometimes starting by itself right after RichOS opened, using your usage, when its first check after opening failed; it now waits until you next write in that conversation
- Fixed RichOS sometimes skipping the review of work a Codex task handed back or reviewing a different commit than the one Codex named; when no review can start, Codex and your team are now told why
- [technical] Fixed a teammate's finished work never finishing its cleanup when bringing it into your project had to be tried again; the files it changed were also sometimes missing from the Output panel
- [technical] Fixed the American spelling check misreading shell scripts a teammate wrote that have a case statement inside a command substitution
- [technical] Fixed a task handed to Codex staying stuck when its first start was cut off before Codex launched; trying again now starts it
- [technical] Fixed RichDoctor recording Forward Delete on the desktop as done while the item stayed; it now counts the items that really left the desktop

## 1.3.8

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.8)

- Added My RichOS, off until you turn it on in Settings, How it looks: a live monitor on the bar on the left, under your Mac's resources square, that shows whether RichOS is using tokens right now and how fast and how much memory the RichOS apps use; point at it for the last 15 minutes and open Tokens or Memory to see each chat, model and app
- Added resting the pointer on a file or folder in RichFiles List or Columns view to see its kind, size and date
- Changed Rich's recommended and default effort on Opus to High, including when RichOS moves him from Fable to Opus by itself; a level you already chose stays
- Changed work cut off when RichOS closed unexpectedly, for example in a crash, to wait until you write in that conversation instead of starting again by itself; the conversation says it is paused and writing anything there carries on Rich's answer or the team's job
- Changed renaming in RichFiles List and Columns view to happen right in the list: press F2, choose Rename or click a selected item again after a pause, then type the new name and press Return
- Changed Open With in RichFiles' right-click menu to list the apps that can open the file with their icons, the default first, followed by Choose Another App…
- Changed the RichFiles sidebar into a folder tree: only folders that hold other folders get an arrow, the arrow opens them in the sidebar without changing the files on the right and open folders stay open
- Changed how RichFiles shows files: a selected item gets a light fill instead of a heavy outline, the item under the pointer is tinted, clicking empty space deselects and right-clicking an item selects it; in List view the columns fit their names and the mouse wheel scrolls sideways
- Changed arrows and Steps in the RichGlance editor to come in Small, Medium and Large, with a much bigger Large; a new arrow starts at Medium and a size you pick after placing a step is used for the next one
- Changed RichGlance's menu bar icon to show the RichGlance eye instead of a viewfinder
- Improved the main buttons in RichFiles dialogs and Disk Cleanup's Move to Trash to be easier to read in light and dark mode, for example Create, Rename, Search and Connect
- Fixed RichOS using your Claude usage as soon as it opened: messages, Codex reports and reviews of Codex work left from while it was closed now wait until you next write, talk or answer a question in that conversation
- Fixed pasting a copied file or folder into its own folder in RichFiles doing nothing; it now makes "name - Copy", then "name - Copy (2)"
- Fixed the effort steps in Settings jittering when the pointer was over "Recommended"
- Fixed the model and effort you picked in Settings being lost when you closed the window or quit RichOS with Settings still open
- Fixed Forward Delete on your Mac desktop not moving a folder you just made with New Folder to the Trash before you named it
- [technical] Fixed double-clicking a symbolic link to a folder on your Mac desktop opening it in Finder instead of RichFiles

## 1.3.7

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.7)

- Added Rich's profile: click his name or picture in a conversation to open it at the side, with what is under way for you right now, the model he thinks with and buttons to message him or talk to him
- Added RichBrief to the bar on the left: one page to start or stop meeting notes, see how long a recording has run, open the notes once Rich has written them, reconnect a disconnected calendar and pause meeting prompts; its button shows a dot while a meeting is being recorded
- Added RichGlance to the bar on the left: a page with Capture… and RichGlance's settings, including the capture shortcut, what Return does after a capture, Recent Captures, the menu bar icon and using RichGlance as your default image viewer
- Added dragging companies in the sidebar into any order; Home, Settings, RichFinder and every other list of companies follow it
- Added asking Rich how much memory RichOS and its companion apps use: RichDoctor now records it every minute, so Rich can tell you how it changed over the last two days and 90 days and whether one may be leaking
- Added asking Rich how much Codex usage you have left, including your banked resets and credit balance
- Added resizing RichFinder's results by dragging any edge or corner; RichFinder keeps that size and grows to it when results appear
- Added Capture Again and Copy Text to RichGlance, each with its own shortcut: Capture Again takes the same area as your last capture and opens the two side by side, as before and after or with the changed pixels marked; Copy Text copies the words in an area you select
- Added Copy Text, Pin to Screen, Attach to RichOS Chat and Compare to every capture in the RichGlance editor and in Recent Captures: a pinned picture floats above your other windows with its own opacity and click-through; an attached one waits in that chat's message box until you send it
- Added a search box to Recent Captures in RichGlance that finds captures by the words in them, leaving out anything you redacted; you can also drag a capture from Recent Captures into another app as one picture with its marks
- Added Keep Only Redacted Copy… in RichGlance to replace a kept capture with its redacted version so the original is gone
- Added Capture when RichOS is quit to RichGlance, on unless you turn it off on the RichGlance page: your capture shortcuts work from the moment you log in, even with RichOS closed, with a menu bar icon for Capture…, Capture Again, Copy Text and your pinned pictures that you can hide
- Added a Line tool to the RichGlance editor (press L and hold Shift to snap it straight) and a Thickness menu from 1 to 16 pixels for lines and boxes
- Added editing a picture open in the RichGlance viewer: choose Edit, Edit, press Command-E or click the pencil button to mark it up in the editor
- Added window tiling and a window switcher to RichFiles Window Gestures, each off until you turn it on in RichFiles Settings: drag a window's title bar to an edge or corner of the screen or press Control-Option-Command with an arrow, 1 to 4 or Return to tile or restore it; press Control-Option-Command-W to pick any open window, minimized ones too
- Added double-clicking a folder on your Mac desktop to open it in RichFiles, on by default in RichFiles Settings, Keyboard, once you allow RichFiles Window Gestures in macOS
- Added Group by Type to the sort menu in RichFiles, keeping your chosen order inside each kind of file
- Added Choose App… to Open With in RichFiles to open a file in any app
- Added Transfer May Be Stalled to the Transfers button in RichFiles when a copy or move has made no progress for 15 seconds
- Changed the RichGlance screenshot editor to one window with your Recent Captures in a shelf along the bottom that you can hide: click a capture to switch to it with its marks and Undo kept, start a new capture from the editor and zoom in and out
- Changed marks in the RichGlance editor: arrows are solid with a soft shadow, boxes and redactions have no white border and get a handle on each side to resize them one way; every tool keeps its own color, size and thickness you last used, even after a restart
- Changed Recent Captures in RichGlance to be on unless you turned it off, with a new choice to keep captures on this Mac for 7 days or until you delete them
- Changed Disk Usage… in RichFiles into a disk cleanup view in its window: see what takes up space in a 3D picture or in lists of the largest items, large files, old installers and duplicates; add files to a review list and move them to the Trash with Undo Move; then put them back or delete them for good and see how much space you got back
- Changed New Folder in RichFiles to ask for the name first and create the folder only once you confirm it; if the suggested name is taken, the folder gets a number
- Changed every RichFiles window to remember its own size, place and pane widths instead of only the first window; a window you left partly on another display stays there as long as you can still reach its title bar
- Changed the Mac desktop shortcut that moves selected items to the Trash to Forward Delete (Del or Fn-Delete on a Mac laptop) instead of Delete; it now also works when you press it right after clicking an item
- Changed handing work between Rich and Codex to need no setup: Rich starts a separate Codex chat for each task he hands over and messages from a Codex task you started yourself arrive in a chat called Codex in the company whose project folder the task works in; work in a folder no company has waits until one does
- Changed Codex work started from a RichOS conversation to run with full access to your Mac instead of only its own folder, so it can finish the whole job
- Changed RichFiles, RichGlance and Window Gestures to switch to the new version by themselves after a RichOS update, from your next update on: each waits until you are not in the middle of something, such as a copy or unsaved marks, then reopens your windows where they were
- Changed RichOS to stop using your Claude usage to get a new conversation ready when it opens onto Home; it does that once you choose a company or open a conversation
- Changed About in RichOS, RichFiles and RichGlance to show the RichOS version and its build number, such as Version 1.3.7 (20261124.118)
- Changed RichScribe's menu bar icon, its menu and its button on the bar on the left to show the RichScribe symbol instead of a microphone
- Improved Talk to Rich after you interrupt him while he is speaking: he knows which sentences you actually heard, so if you ask him to go on he picks up at the first one you missed; if you only say okay, he answers briefly and waits
- Improved SwearMeter to show your count as soon as RichOS opens, from the last saved count, while it reads your Claude and Codex history again in the background once an hour
- Improved the splash screen to play while RichOS is still getting ready and to give way only once Home is ready
- Improved the RichOS window to disappear the moment you click its red close button
- Improved RichFiles to show a folder's first items sooner, open Open With at once while it looks for apps and let you widen each column in column view
- Improved typing the start of a file's name in RichFiles to land on the right file even while the folder is still loading
- Improved Make a video to remember your microphone and pointer choices from your last video, from either Make a video button, even after RichOS restarts
- Improved Codex work that reaches its usage limit: RichOS now uses one of your banked resets by itself, before the work starts or the moment the allowance runs out, starting with the one that expires soonest and says so in the conversation
- Fixed chats showing Working and Rich saying work was still running when nothing was running anymore, for example after RichOS restarted; when RichOS cannot confirm a job's status it now says so
- Fixed Codex work that stopped partway ending without a word: the conversation is now told why it stopped; resuming hands Codex the unfinished request again
- Fixed RichScribe cutting off a dictation in progress when RichOS restarted itself to finish an update; from your next update on, it finishes first
- Fixed RichOS sometimes failing to come back after it restarted itself to finish an update; this works from your next update on
- Fixed RichFiles on some Macs that use RichGlance refusing to copy or move files and not keeping Undo after it restarted
- Fixed the splash screen's sound sometimes starting late, being cut off before its end or not playing the first time you open RichOS after starting your Mac
- Fixed RichGlance showing Retina screenshots and other high-resolution pictures twice as large as Preview does at their real size
- Fixed the names that appear when you point at a button looking wrong in Make a video recordings: the screen showed through them, their arrow was missing and the one for Settings was blank
- Fixed Make a video leaving out the Git view in the Output panel; it now records it as it shows on screen
- Fixed Escape not closing RichCleaner's window right after it opened
- Fixed RichCleaner showing RichFiles' icon in its capture panel, Recent files and settings; its search box now says it searches your filed Desktop files
- Fixed the name beside an app's icon at the top of its page or settings, such as RichPass, not lining up with the middle of the icon
- [technical] Added a short note to Codex's own instructions on this Mac that points Codex to the RichOS guide, so a Codex task reaches Rich over one connection
- [technical] Added to RichDoctor's reports, without words, file names or window titles: when Talk to Rich was cut off while speaking, how the splash sound played, whether its memory readings work, how Codex messages and jobs went, including usage limits and banked resets, whether RichFiles, RichGlance and Window Gestures restarted after an update and timings for the new RichFiles and RichGlance features; Bust a bug reports now also carry timings of closing the window and of recording the Output panel's Git view

## 1.3.6

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.6)

- Added When Fable is almost used up in Settings, under Rich's model and effort, on by default: instead of pausing, Rich and your team switch to Opus while your weekly quota has room and go back to Fable when it resets or, if you choose and have a second Claude account, move to an account that still has Fable first; a reply stopped by the Fable limit is tried again on Opus by itself and a note above the message box and in the chat says when the model changed
- Added a Fable limit bar to each account in Claude accounts; the Usage panel also marks where Rich switches to Opus
- Added New Terminal at Folder and New Terminal Tab at Folder when you right-click a folder in RichFiles
- Added pressing Delete on the Mac desktop to move the selected items to the Trash, on by default in RichFiles Settings, Keyboard, once you allow RichFiles Window Gestures in macOS
- Changed RichFiles to open as its own app in its own window instead of inside RichOS: the RichFiles icon on the left shows a page with Open RichFiles and three of its settings or, once you turn on Always open RichFiles in its own window there or in Settings, opens the app right away; Show in RichFiles in the Output panel and Make a video work with that window too
- Changed Backspace in RichFiles to go back to the previous folder; to move files to the Trash, press Delete with Fn or Command or use a separate Forward Delete key
- Changed RichGlance to open a picture smaller than its window at its real size instead of stretching it, to zoom from 5% up to 20 times and to remember its window's size and place
- Improved RichFiles to select a file the moment you press on it and to show Opening folder… while a folder opens
- Fixed Dock gestures and the other RichFiles Window Gestures stopping after an update: the helper you already allowed now starts again by itself, so nothing has to be turned on or allowed again
- Fixed the line in RichFiles Workspaces that says saving or opening a workspace failed being too faint to read easily in light and dark mode
- [technical] Added the Delete shortcut on the Mac desktop to RichDoctor's reports, without any file names
- [technical] Changed the weekly point where Rich moves your team to your next Claude account or pauses it to follow the measured pace when Claude reports a precise reading, up to 99.9% instead of 99%
- [technical] Changed how often RichOS asks Claude for your usage: every 5 minutes for the account in use, every minute only while an account is past 80% and filling fast, every 30 minutes for an added account not in use and every four hours for a free weekly reset offer; Refresh in the Usage panel now shows the latest saved reading
- [technical] Changed Rich's team to use Opus at medium for small design changes such as colors or alignment and Opus at high for routine architecture work such as adding a field or an endpoint, keeping Fable for original design, big strategy and deeper architecture; while Fable is almost used up, new jobs start on the fallback model and a job stopped by the Fable limit carries on from its saved progress

## 1.3.5

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.5)

- Added Needs you at the top of your chats, oldest first, for every chat with a question for you, work that stopped or a chat back as you asked; every chat also carries a mark that says Working, Paused, Stopped, Back, New or how many questions are waiting
- Added Bring back later… and Mark as unread when you right-click a chat: Later keeps it out of the way until this evening, tomorrow morning, Monday morning or a time you pick, then puts it back in Needs you; a new question or a problem in it brings it back sooner
- Added Undo for a few seconds after you archive or unpin a chat or bring one back later, also with Command-Z
- Added Mac notifications with sounds while RichOS is in the background when Rich needs you, work stops with a problem, a job that took five minutes or more finishes or a chat comes back as you asked, plus a sound when you pick an answer on a question card; clicking a notification opens that chat and Notifications in Settings turns either off
- Added a line above the message box that says how long your team has been working on that chat or, while the work is paused for your usage limit, about when it continues by itself
- Added Since you were last here in a chat you come back to, with the chat opening right there
- Added Window and Display beside Region when you capture with RichGlance, plus a 3, 5 or 10 second delay and an option to show the pointer; Return copies the picture or, if you choose so in Settings, RichGlance, opens it in the new editor
- Added Scrolling Capture… in RichGlance to turn a page longer than the screen into one long picture to copy, edit or save: scroll the area yourself or let RichGlance scroll down, right or both once you allow it in macOS; when the views cannot be joined exactly, RichGlance says so instead of giving you a broken picture
- Added a screenshot editor in RichGlance with arrows, text callouts, boxes, highlights, numbered steps, redaction and crop in four colors and two sizes, with Undo; Copy Image and Save PNG… make one flat picture in which whatever is under a redaction is gone
- Added Recent Captures in RichGlance, off until you turn it on in Settings, RichGlance or in its own window: it keeps your screenshots and their marks on this Mac for seven days so you can open one and change it again, also with Edit Last Capture or the Edit… button on the Copied note; turning it off deletes them
- Changed a reply to your message that was cut off by RichOS quitting, restarting or crashing: Rich now picks it back up by himself after checking what was already done, with a note above the message box; after three tries RichOS stops and tells you
- Changed the chat list to show all of a company's chats at once, without Show more; an archived chat now comes back when something new happens in it
- Changed updates to replace RichOS in your Applications folder, where you open it, instead of keeping the newer version in a second copy in your home folder; a second copy you already have is tidied up the next time you quit and, if macOS asks for your permission first, Settings, Updates says so and Try again finishes the update once you allow it
- Improved the splash screen to start sooner after you click RichOS in the Dock
- Improved the microphone level in Make a video in light mode: the bars that are not lit are a much lighter gray, so the level stands out
- Fixed the splash screen sometimes staying blank or playing a second time from the start; it now plays once to the end
- Fixed Make a video leaving out RichFiles when it was open inside RichOS and RichCleaner's own window when it was in front
- Fixed the name that appears when you point at a button on the left-hand bar being hidden behind RichFiles
- Fixed System-wide window gestures doing nothing on the first click of an app's Dock icon after the Dock had brought that app's window back by itself
- Fixed the gray descriptions in RichFiles Settings being too faint to read easily in light and dark mode
- Fixed Keep chat alive sometimes holding up your team's work in that chat when its check never got an answer
- Fixed meeting notes getting stuck on one meeting when RichOS could not save its progress, which kept the notes of later meetings from being written
- [technical] Added a second line under a chat's mark in technical mode naming who is working on it and on which model, why it stopped or which usage limit paused it
- [technical] Added start-up timings, splash screen events, update installation outcomes, how long Make a video took to record RichFiles and why a RichGlance scrolling capture could not finish to RichDoctor's reports; Bust a bug reports now also carry RichCleaner recording timings and chat list and notification outcomes, without anything from your chats
- [technical] Changed Rich's team to use Fable at medium for product direction on a feature (what it should do, for whom and why) and to check an important answer for blind spots on the same model and effort that answer ran on
- [technical] Changed the Codex review of your team's work to run on GPT-6.2 Sol at high effort
- [technical] Fixed rare cases where your team's work could stall or lose track of something: a teammate whose refused start could still be retried being withdrawn when the job finished, a damaged record in one chat stopping new teammates in every other chat, a rewritten assignment after the first one was refused being unable to finish, the Output panel missing files a job had already added to one repository when adding them to the next had to be retried, a review verdict or home picture milestone being lost when passing it on failed, cleanup at the end of a reply stopping when it could not open its archive and a running review being treated as finished
- [technical] Fixed Rich missing a follow-up he was waiting to pick up after a brief read failure and keeping an older version of an onboarding note after the same note had been restored many times
- [technical] Fixed Rich's check that his pushes are not failing on GitHub judging an older push after a newer one from another copy of the repository; it also no longer forgets a push repeated with nothing new or made from a copy that was later removed
- [technical] Fixed reviews of Codex handovers dropping one of two jobs handed over at the same commit, counting other jobs' failed tries against a new one or reviewing an older version of a handover whose instructions arrived late
- [technical] Fixed low-disk cleanup skipping unused iPhone simulators when Xcode is installed outside the Applications folder and removing a Rust build folder when it could not tell whether a build was still using it

## 1.3.4

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.4)

- Added RichGlance, an image viewer that comes with RichFiles: right-click a picture in RichFiles or Finder and choose Open With, then use the arrow keys to go through the pictures in that folder, Control and scroll to zoom, drag to move around and Escape to close; GIF and WebP pictures play and File, Open in Preview opens the picture for editing
- Added an info button in RichGlance that shows the note, keywords, folder and date RichCleaner saved for a picture: point at it to take a look, click it or press I to keep it showing, with Show by default and a shortcut you can change
- Added Default image viewer in RichFiles Settings: one switch makes RichGlance open your pictures everywhere on your Mac, in Finder and on the Desktop too; turning it off brings back the apps you had before
- Added Capture Region… to RichGlance's File menu: drag out an exact area of your screen with a magnifier and its size in pixels, move a corner one pixel at a time with the arrow keys, then press Return to copy it as a picture or choose Save PNG… to keep it as a file; turn on Capture from any app under RichGlance in Settings to start one from any app with Control-Shift-C or a shortcut you choose while RichOS is running, even with its window minimized or closed
- Added Make a video on every screen besides the home screen, at the top right of Settings: it records RichOS as you use it, text you highlight included, with or without your voice and the mouse pointer until you press the red Stop beside the settings button, then lets you watch it and save it as a video file
- Added a Git tab to the Output panel that shows the history of the repositories connected to the chat's company, either just the changes Rich's team made from this chat or the whole history, with each change shown before and after side by side; a Git button in RichFiles does the same for the folder you are in and View Changes on a text file the team changed opens it the same way
- Added Filter by filename above the list of a chat's files in the Output panel
- Added Rich's team reading any website in the browser you are already signed in to, such as your store's admin or a report behind your sign-in: it opens the page in the background, presses only what shows more of the page, such as a tab or a closed panel, never anything that sends, saves, buys, deletes or posts and closes only the tabs it opened
- Added Keep chat alive at the top of every chat, off until you check it: while your Mac is on, it keeps that chat ready so Rich answers right away when you come back hours later or the next morning, for a small hourly cost to your Claude Code quota
- Added Context meter in Settings, off by default: it shows at the top of each chat how full Rich's context window is when he talks with you and when he directs your team, such as "Rich 50% 500k/1000k"
- Added an effort level under each of Rich's models in Settings, now called Rich's model and effort: five steps from Low to Max, kept separately for Opus and Fable, with the recommended level marked and a warning if you pick Max; a change also reaches chats that are already running
- Added follow-ups that wait for something: when you ask Rich to tell you or do something once his team has finished a job or you have answered one of his questions, he now picks it up in that chat by himself when that happens
- Added System-wide window gestures in RichFiles Settings, both off until you turn them on: double-click any app's title bar to make its window fill the screen or put it back as it was and click the front app's Dock icon to minimize its window or bring it back; once you allow them in macOS they keep working after you quit RichOS and RichFiles
- Added a short Updated to RichOS note beside Settings once an update is in place, with See what's new
- Changed Rich to run on Fable by default both when he talks with you and when he directs your team; if you were on Opus you are now on Fable too and Opus is still one press away in Settings
- Changed every splash screen to play from start to finish: a click or key no longer skips it, holding Space no longer pauses it and the light that followed the mouse pointer is gone
- Changed your company's name to appear only on images you save from Your openings, no longer on the opening itself
- Changed Rich's team to skip the design mockup it makes before building a new or changed screen when you tell it you approve the design without seeing it
- Improved opening RichFiles the first time: RichOS gets it ready in the background after starting and a click before then shows Opening RichFiles… at once instead of seeming to do nothing
- Improved Rich in a long chat to follow your latest Your instructions once that chat has been compacted, instead of only from your next new chat
- Improved updating so you can follow it to the end: a small button beside Settings shows the download and the check that follows even while Settings is closed, the Updates row shows each step with a running clock and a short countdown appears before RichOS restarts
- Fixed Make a video recordings whose picture and sound stopped partway through, often after about 15 seconds
- Fixed turning on your voice in Make a video making RichOS think a call had started and offer to take notes
- Fixed RichCleaner's own window not closing with its red close button; Escape now closes it too
- Fixed the home screen picture showing up half built or already finished after the splash screen; it now builds itself in front of you once the splash is gone
- [technical] Added a launch log that keeps the timings of every start of RichOS, including starts from the Dock or Finder
- [technical] Added the timings of the Git view, RichGlance and its captures, the window gestures and updates to RichDoctor's reports, without file names, notes, window titles or anything on your screen
- [technical] Changed Rich's team to start every teammate on a model and an effort level picked for the kind of job, such as Opus at high for everyday coding and Fable at medium for hard problems, never at Max
- [technical] Changed Rich's team to drop a review finding no user would notice instead of filing it as a follow-up

## 1.3.3

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.3)

- Added Your openings in Settings, under Splash screen: a gallery of the opening screens you have, with more earned as you use RichOS, such as for the AI power you harness and your months with Rich; play any of them, make one the opening RichOS starts with or have a different one each day, save one as a picture in your Downloads folder and add your company's name in gold to every opening
- Added stages to the home screen picture as Rich learns more, from One Light at the first memory to Self-Made at 2,500: each stage lights up a new part of the picture, a line says how far the next stage is, new lights arrive with how many are new since you last looked, Watch it grow plays your picture from its first light and Rich mentions a new stage once in his next reply
- Added Make a video at the top right of the home screen: record the picture with or without your voice and the mouse pointer, stopping when you choose or after Watch it grow plays once, then watch it and save it as a video file
- Changed the splash screen to show at every start, since it now covers RichOS starting up; its switch in Settings now turns off the splash screen's new two-note sound instead
- Changed two of Rich's team members of the same kind working at once to show as, for example, Mark and Mark2 instead of both as Mark
- Improved starting RichOS: the splash screen now appears almost the moment you click RichOS and an update you downloaded is put in place when you quit instead of holding up your next start
- Fixed the setup screen appearing after every update: RichOS now installs its new engine by itself while you keep working and anything already running carries on
- Fixed what you told Rich during onboarding and what his team found then not reaching his memory of you and your companies; it is now added by itself and shows on the home screen picture without a restart
- Fixed the home screen showing the example instead of the picture of your connected repositories while RichOS's engine was being installed, being replaced or had been opened in Finder; that last case also made RichOS download the engine again

## 1.3.2

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.2)

- Added RichFiles on the navigation rail, a file browser with a folder tree, the full path and full file names, tabs, Windows or Mac keyboard shortcuts, Compare Folders, Find Duplicate Files and Disk Usage; Undock RichFiles opens it as its own app and Show in RichFiles in a file's menu in the Output panel opens that file's folder
- Added the five tools that come with RichOS to a new user's first screen, each saying what it does when you point at it; while Rich reads up on you a card offers Turn on RichScribe, which asks for its key, your microphone and Accessibility right in the card; when he comes back with his questions, Talk now lets you answer out loud
- Added Rich's team reading your LinkedIn profile and the LinkedIn pages of the companies on it in the browser you are already signed in to: it opens them in the background, reads them with the Accessibility permission RichScribe uses and closes only the tabs it opened
- Added moments to Rich's answers about a video or recording: each shows a time and the words said there and pressing one plays it from that moment in the Output panel; a YouTube video he watched is saved in Downloads, RichOS Videos so it can play there
- Added audio and video recordings, such as MP4, MOV, MP3, M4A or WAV files, to what you can drop on the window or add with the + button in the message box: like a folder, a recording of any size stays where it is on your Mac and Rich reads it there
- Added Source links to meeting notes: every decision, commitment and open question ends with the time it was said and pressing it opens the transcript in the Output panel at that passage; the notes now start with the decisions
- Added asking Rich about a call while RichBrief is still recording it: in that call's conversation he can read about the last minute of what was said
- Added more ways to ask Rich about past meetings: draft a follow-up email you can copy, see who owes what across your meetings, spot what could catch you out in an upcoming meeting and check whether a draft rests on a decision that later changed
- Added a notice in the conversation when your Google or Microsoft calendar is disconnected, with a Reconnect button; meetings on that account stop prompting from the calendar until you reconnect and when your browser cannot open RichOS shows the sign-in address to open yourself
- Added filing several Desktop files at once in RichCleaner: select them, say one note and they move together into one folder, each with its own Undo; Rich can show you the set again later
- Added RichOS cleaning up its own leftovers by itself when your Mac's disk drops below 15% free, checking every 15 minutes while it is open; before, it cleaned up only around starting and quitting
- Added a SwearMeter button on the navigation rail while Show SwearMeter is on: point at it to see the last 30 days, a daily average, all time and each month; click it to keep the card open
- Added Space to open Talk to Rich from the home screen, as Enter already did
- Changed onboarding to four quick inputs (your name, your gender, your website and your public profiles): Rich's team reads up while you get on with your day, then he comes back by himself with his read of your business, only the questions nobody else can answer and a finished piece of work as a file; a later company asks only for its website
- Changed Rich to tell you plainly what he or his team could not read or reach and work with what was found, instead of asking you to sign in, export, paste or connect it
- Changed SwearMeter to also count, on your Mac, what you typed in Claude Code and Codex; the home screen now shows the last 30 days and Settings shows all history, the last 30 days and each month
- Changed the home screen's picture to show your own work from the repositories connected to your companies: their documents, numbered decisions and days with commits; without a connected repository it still comes from company memory
- Improved meeting notes to arrive sooner after a call ends: RichBrief now transcribes the call while it is still going on
- Improved RichCleaner to file into a folder you already have, starting with the ones it used recently; when it cannot pick one it tells you what to do
- Fixed RichScribe dropping words in longer dictations and adding words you never said, such as "Thank you." at the end
- Fixed RichScribe's Live preview going blank or stalling after a slow update and taking a long time to show new words after a pause
- Fixed opening a filed original kept in iCloud failing with a message to try again later; RichOS now downloads it, shows Downloading from iCloud… and opens it
- Fixed Rich sometimes answering a false internal warning on screen right after he saved your notes or instructions
- [technical] Added RichFiles' timings, without file names, to RichDoctor's reports and recent moment playback results to Bust a bug reports
- [technical] Added build output in repositories connected to RichOS to its cleanup, removed only when no build uses it and nothing in it changed recently; a drive holding the shared build caches running short also starts the cleanup
- [technical] Changed Dean and the 12 teammates on the teammate shelf that ran on Sonnet to run on Opus, so every shelf teammate now does; a teammate you already added from the shelf keeps the model it had
- [technical] Changed what a teammate gets when Claude Code would stop to ask permission for its command: Claude Code's own reason and a prompt to do it a simpler way, in place of an error from RichOS and a separate check on delete commands
- [technical] Fixed removing a finished teammate's branch getting stuck on a lock Git left behind; a removal that keeps failing is now reported to Rich

## 1.3.1

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.1)

- Added Search folders to Settings, so you choose what RichFinder searches there instead of naming one folder in RichOS's settings file: choose Off, Chosen folders or All eligible, tick folders in your home folder or on a connected drive, see how many documents RichFinder covers and press Reindex; system folders, app data, hidden folders and code dependencies are never searched, All eligible skips code project folders and a change works on your next search without a restart
- Added Rich in each company to Settings, Search folders: limit which of your search folders Rich can search in that company's conversations; Rich can also search only the folders you name
- Added a Sources list beside RichFinder's results: uncheck a folder to leave it out of this search only, see which folders could not be searched because they are offline or RichOS has no access and open Search folders from there
- Changed the Super Finder checkbox and status line in RichFinder to say RichFinder
- Fixed choosing a word-for-word match in a reply Rich gave in several parts opening only the conversation; it now takes you to the part with the match

## 1.3.0

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.3.0)

- Added RichBrief meeting notes: when another app such as Zoom or Microsoft Teams starts using your microphone or a meeting on your connected Google or Microsoft calendar is a minute away, RichBrief offers Take Notes at the top right of your screen; nothing is recorded until you press it, the recording of both sides stops by itself when the call ends and Rich then posts the summary, decisions, your actions, other people's commitments and open questions in the conversation you had open, with the transcript in the Output panel
- Added Start meeting notes and Pause meeting prompts to Settings: record a conversation in person until you press Stop or stop RichBrief offering notes until you press Resume
- Added Try again when RichBrief could not prepare your meeting notes: it makes them again from the saved recording without recording anything new
- Added asking Rich about past meetings: in a company's conversations he can read that company's meeting notes and transcripts
- Added a navigation rail along the left edge of the window with Home, Chats, RichFinder (the search ⌘K opens), RichCleaner, RichScribe, RichPass and Bust a bug; your Mac's resources square and your initials, which open Settings, moved onto it from the bottom of the sidebar and stay in view when you hide the sidebar
- Added documents to RichFinder: name one folder in RichOS's settings file and RichFinder finds its Markdown notes on your Mac by what they are about with Super Finder or word for word with Require quoted text and its pictures, PDFs, Office documents, audio and video by the notes and labels RichCleaner gave them; Open original opens the file and Rich can search the same folder for you
- Added Conversations and Company memory to RichFinder: it finds your messages and Rich's replies in all your conversations by what they are about and choosing a message takes you to that exact message; where your team keeps company memory, View record shows the matching record and where it came from
- Added RichPass on the navigation rail: a free password maker that makes the same strong password for each website again from your master passphrase every time and never saves it; Download RichPass saves it as one file you open in Safari, Chrome or Firefox, even offline
- Added protection for your copy of RichPass on its page and in Settings: while RichOS is open it puts back the exact original if anything changes, renames or removes the file and tells you to reopen it
- Changed RichCleaner's window to say when RichCleaner is off and offer Turn on RichCleaner instead of showing filing steps that cannot work yet
- Changed the Bust a bug panel to mention that RichDoctor in your menu bar can file the same report if RichOS ever won't open
- Changed your Mac's request for access to your Desktop, Documents, Downloads or a removable drive to say what RichOS uses it for
- Changed the RichScribe and RichCleaner settings to show their icons beside their names
- Fixed the first click in the RichOS window doing nothing when RichOS was not the app in front, such as right after you closed RichCleaner's window
- Fixed the tooltip on the message box's work status staying on screen after you moved the pointer away when that status updated
- Fixed the SwearMeter count in Settings being partly hidden under the bottom of the menu when you turned on Show SwearMeter
- [technical] Added RichFinder's timings, without your search words, to Bust a bug reports and RichDoctor's reports and RichPass's protection checks, without file names or contents, to RichDoctor's reports
- [technical] Fixed a ready-to-land handover from Codex being skipped without a review when it listed its repositories one per line; one naming no repository RichOS can review now gets a reply saying so

## 1.2.9

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.2.9)

- Added writing help to RichScribe's menu in the menu bar: Clean up last dictation tidies what you just said and Rewrite selected text changes text you selected the way you tell it out loud; Claude shows the original beside its revision and nothing changes until you press Replace or Copy; RichOS asks before your text first goes to Claude
- Added Vocabulary to Settings, RichScribe: choose a company and save how its names are spelled and RichScribe types them that way; you can also switch the company from RichScribe's menu
- Added Recover last draft to RichScribe's menu, which keeps what you last dictated for 30 minutes while RichOS is open so you can copy it again
- Added Live preview to Settings, RichScribe, More options: turn it on to see your most recent words while you speak
- Added SwearMeter: turn on Show SwearMeter in Settings to see in the home screen's left column how many swear words are in what you have typed or said to Rich and in your question card answers, counted on your Mac
- Changed RichScribe to type only into the app and window where you started: if you have moved somewhere else, your words are copied and kept in Recover last draft instead; it never types into a password field
- Changed the RichScribe bar while you speak to show which app your words go to and which vocabulary is in use, with Finish and Cancel buttons and a warning when another app keeps your key from reaching RichScribe; afterward it says where your words went
- Fixed changing your RichScribe key stopping work Rich still had running in the background in other conversations of the same company
- Fixed a Bust a bug report or Request a feature idea being able to reach GitHub twice when it went out but RichOS never heard back
- Fixed a Claude account added right after removing another being able to take on the removed account's usage, which could pause your team's work
- Fixed a conversation's Output panel failing to list its files or take new ones after RichOS was interrupted while noting a file there
- Fixed the Token spend screen leaving out some requests when RichOS stopped while saving its totals
- Fixed a rule saved to Your instructions being lost when another change to them was saved at the same moment
- Fixed Ask Rich again on a file that is no longer on your Mac showing a message in your name that you never typed
- Fixed RichDoctor not hiding a name in a report when it was capitalized differently and the text nearby had letters such as the Turkish İ
- Fixed RichDoctor waiting forever while looking into your problem when Claude stopped taking in what it sent
- [technical] Added timing details for each RichScribe recording to its log, without your words; RichDoctor's reports now include them along with the previous log file
- [technical] Changed the checks on your team's commands and writes to catch Apple's developer-tools placeholder even when it is reached through a link, to refuse a write when the check for listed names cannot run and to stop correcting spelling inside text in code
- [technical] Fixed rare cases where your team's work could be lost or skipped: a teammate's work removed during cleanup when its record was incomplete or it saved new changes while stopping, a worker treated as finished before its last result arrived, a prepared teammate set aside before it started or a review of an earlier job counted for a later one
- [technical] Fixed Rich's check that his push is not failing on GitHub judging a later commit than the one he pushed or ignoring a push that reported an error after it went through
- [technical] Fixed a teammate's ordinary command being refused when it only printed, searched for or quoted a shell's -c option or a visible-browser option, for example in a commit message

## 1.2.8

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.2.8)

- Changed the home screen once you have added a teammate: your own memories now light up in gold in front of a dimmed example marked "Example, not yours", which fades as yours grow and is gone at 2,500; before, there was no picture until you had about 2,000 memories
- Changed the home screen's left column once you have a team to also show how many memories Rich has from you, how many teammates are working now, sources understood and decisions and lessons remembered
- Improved how soon your memories appear on the home screen: the picture no longer waits for them, they are drawn in as soon as RichOS has read them and they show at once on later launches while they are unchanged
- Fixed RichDoctor not being brought up to date while it was running with a window or a report open; RichOS now tries again every minute and updates it once its window is closed
- Fixed RichOS closing a minimized or hidden RichDoctor window to bring it up to date, which lost what you had typed in it

## 1.2.7

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.2.7)

- Changed the home screen's right-hand column from your whole team to Working now: it lists only the teammates working at that moment, up to six with their roles; when nobody is working the column is not shown
- Fixed RichDoctor never being updated after it was first installed; each newer RichOS now replaces it and RichDoctor's reports show the RichOS version it came with
- Fixed RichDoctor's window not moving when you dragged it by its top strip, including while a panel was open in it
- [technical] Added your team picking up the teammates defined in your companies' repositories that use the RichOS engine each time work starts, with a company's own definitions first in its conversations; a teammate that exists only in RichOS or that you changed in RichOS since it was last brought over is left as it is

## 1.2.6

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.2.6)

- Added a + button to the message box that opens your Mac's file picker for files and folders; a folder, picked or dropped on the window, is handed to Rich to read where it is instead of being turned away
- Changed the message box to one wide box: when empty it reads "Type here… OR…" with Talk to Rich on the line below, it grows as you type and the +, the status line, Output, Stop and Send sit in a row under your words, each with a tip when you point at it
- Changed RichDoctor to send a report by itself once it can when your Send did not get through because you were offline, the reporting service was busy or out of reach or RichDoctor quit while sending, instead of offering it again as unfinished
- Changed closing RichDoctor's window while it is looking into your problem so it no longer cancels: reopening carries on with Claude and a passing Claude problem, such as a timeout, is retried by itself before you are asked to press Retry
- Changed Prepare without AI in RichDoctor to ask when the problem happened, what you expected and what happened just before instead of leaving them for you to fill in; RichDoctor asks the same on a Mac without Claude Code
- Improved adding a screenshot in RichDoctor: Use this image now finishes it in one press instead of two and you still see it on the review screen before you send
- Fixed RichOS opening every time in the conversation it had created most recently, often one you never used; it now starts with no conversation open so you pick one
- Fixed removing an account in Settings, Claude accounts breaking every conversation that had run on it; removing an account now takes only its sign-in and every conversation keeps its history
- Fixed a conversation whose earlier history was missing from your Mac failing on every message and telling you to check your sign-in; Rich now says the history is gone and your next message starts afresh in the same conversation
- Fixed RichOS counting teammates that had stopped when it last quit as still working, so agents showed as busy right after it started and could hold back an update
- Fixed Stu being handed the same unfinished jobs again every time RichOS started, although he already had them
- Fixed RichScribe answering "I'm still downloading the voice AI" every time you used it after a start that had not found its speech engine; it now looks again when you use it
- Fixed a Bust a bug report or Request a feature idea that Rich had written up being lost when RichOS quit, restarted or crashed before you sent it; it now stays on your Mac with your own changes, you can close the panel and the same button brings it back
- Fixed Send in Bust a bug making you wait for Rich to check your report again after he had made the change you asked for and sometimes needing a second press
- Fixed a Bust a bug report or Request a feature idea waiting to go out being lost when you pressed Change it and then Done without changing anything or when Rich could not make the change you asked for; it now goes back to waiting as it was
- Fixed RichDoctor offering a report you had already sent as an unfinished report to continue; choosing Start a new report now also stops it offering the old one and opening a saved report no longer changes the time it says it was saved
- [technical] Fixed a conversation that Claude Code could not start being tried again for every message waiting in it; after two failed tries the rest stop at once with the same reason and a failed start leaves no files behind
- [technical] Fixed Stu being unable to take on work in a conversation whose earlier history was missing from your Mac; Rich is told once and Stu's next job starts afresh
- [technical] Fixed Rich and Stu being told at the end of a turn that RichOS could not check a push's CI results when the push command ended in a redirect like 2>&1; a push that names its folder, remote or branch with a variable is now left unchecked
- [technical] Fixed the cleanup when Rich's or Stu's session ends running out of time before it could remove the temporary files its commands had made

## 1.2.5

[GitHub release](https://github.com/RichSpark/RichOS/releases/tag/v1.2.5)

- Added a live square at the foot of the sidebar, opposite your name, showing how busy your Mac's processor and memory are; point at it or click it for the last minute in detail and right-click it to choose Readout, which also shows both as percentages
- Added RichCleaner (Settings, RichCleaner), which works with RichScribe: select a file on your Desktop, tap your RichScribe key and say what it is; RichOS files it in a fitting folder inside one you choose and keeps your note for you or Rich to find it by later; Recent files lets you search, change a note or undo a filing
- Added Rich asking you before installing a tool your team's work needs and your Mac lacks, such as Apple's command line developer tools, instead of macOS popping up its own request to install them: yes installs it once and the work carries on, no is remembered and telling him to install whatever is needed lets him do so from then on without asking
- Changed talking to Rich from your phone to go only through the RichConnect app: the phone web page is gone, its address now says to use the app and a copy installed on a phone removes itself the next time it reaches your Mac
- Changed the paired phone's card (Settings, Use Rich from your phone): it shows Connected or Reconnecting beside the phone's name and whether it can send you notifications, with what to switch on in RichConnect if not; a phone paired through the old web page is shown as needing to be paired again
- Changed a conversation you left more than 30 minutes ago to stop running in the background when nothing is going on in it; your next message there picks up where you left off, though Rich's first reply takes a little longer
- Changed how your team's finished work is reviewed before it is merged: RichOS now reviews it once by itself, with Codex when "Let Codex review your team's work" is on and with Claude otherwise, instead of Stu starting a separate reviewer
- Changed your team so it can no longer keep your Mac awake or change its sleep settings
- Changed switching to another Claude account, at the weekly or the five-hour limit, so it no longer stops teammates in the middle of their work: they finish on the old account and Stu moves once they are done
- Changed the pause near a Claude usage limit so a teammate's commands still run and only its next request to Claude waits
- Changed how work held at your five-hour Claude limit comes back, whether you chose Pause or Switch: it resumes one agent at a time from 20 minutes before the reset and only while the account stays under 100%, instead of all at once or only at the reset; the rest wait for the reset
- Changed Settings, Claude accounts for an account with no five-hour limit: it shows only the weekly limit and your team is no longer paused for a five-hour limit that account doesn't have
- Changed Rich so he no longer suggests switching Claude accounts just because another account's limit has reset; RichOS pauses or switches by itself when the account in use reaches its limit
- Changed the setup screen to ask for an Ultra subscription on your Anthropic account instead of Max
- Fixed your team being unable to check or save work in a folder where a file or folder name has an accent or other non-English letter, such as café.txt
- Fixed RichOS asking you to set up its engine again when it was already installed and working
- Fixed your team's browser work opening browser windows on your screen or making macOS ask you to allow Chrome's notifications; it now runs out of sight
- Fixed teammates waiting on a long command using a large share of your Mac's processor; a waiting teammate now uses almost none
- Fixed RichDoctor's window popping up over RichOS the first time RichOS starts; it now starts quietly in the menu bar
- Fixed Settings, Updates holding back an update and the question before Quit saying work was still running in the background after all of it had ended, such as when a job record was damaged or Rich had started a helper before his conversation closed; such a job now goes back to Stu at the next start
- Fixed Rich being unable to carry on when a command he had left running finished after his reply; he now continues in the conversation, where you see what he says and can press Stop
- Fixed Settings, Claude accounts showing a switch before it had happened: the account the work still runs on stays first and in use, the screen says "Switching to" the new one or "Can't move yet" while work still runs on the old one and says "Rich now uses" the new one only once the move is real
- Fixed RichOS moving your team off a Claude account with most of its week left and holding their work after one large burst of use was reported all at once or after use of a model that account had seldom used, such as Haiku
- Fixed Stu putting work off because he read another Claude account's weekly use: when he checks usage he now gets the account the work runs on, by name and only its figures
- Fixed your team staying paused for up to five minutes after a Claude usage limit reset, with Settings, Claude accounts still showing the old figures; both now catch up within seconds
- Fixed your team staying on a Claude account after its weekly limit for one model, such as Fable, ran out, with automatic reviews still starting there; RichOS now treats that like the account's own weekly limit
- Fixed Stu's work stopping when one of his steps hit a Claude usage limit: the step is tried once more, on another account with room or, when none has room, after the limit resets; the conversation says when
- Fixed Stu waiting for hours with nothing said when he started a teammate while your Claude usage was on hold; he is now told at once which account is held, why and until when
- Fixed Stu being handed a job he already had or a message he had already acted on again as if it were new, sometimes several times in a few minutes; after a restart an open job comes back to him once, marked as one he was already given
- Fixed jobs stalling until you sent a message: Stu could not start a teammate he had lined up in an earlier reply or one he had lined up when a new message or a finishing teammate woke him
- Fixed a finished job staying open because a teammate Stu had lined up for it never started; such a teammate is now cleared away and any work in its folder is kept
- Fixed Stu being told that a teammate had gone quiet when it had never started, was still working or was waiting on purpose for a usage hold or a time he had set; he is also no longer told about a waiting teammate from another conversation
- [technical] Added Codex's notes reaching Stu by themselves: each new entry Codex writes in one of your Codex channel folders comes to him in the conversation you have open and Rich and Stu can write back in that folder
- [technical] Added dedicated connections between Codex and your RichOS conversations: each Codex task gets its own, messages from Codex go to Stu and you can ask Rich to make a conversation the one new Codex tasks connect to
- [technical] Added the engine's safety checks to your team's work in the app: a file holding a password or access key is refused before it is written; private material, names on your list and your Mac's own memory figures stay out of a repository marked public; British spellings become American where your settings ask for American spelling
- [technical] Added Rich, Stu and your teammates being able to read your Mac's current processor and memory use, with the last minute of history, when it matters to their work
- [technical] Added ways for Stu to clear a teammate he lined up and will not start and to mark a teammate's earlier attempt as replaced by redone work, so the job can close instead of staying open
- [technical] Changed your teammates' and Stu's ordinary commands to run and return their result directly, as in Terminal, instead of being moved to the background; a teammate that is paused still gets the word at once
- [technical] Changed Rich's and Stu's work to go through the same checks as in Terminal before a teammate starts and at the end of each turn; a refused teammate start now says what to fix
- [technical] Improved Download update and Go back in Settings, Updates: they now download from RichOS's new GitHub address first and the old one second, so an update found before the move no longer relies on GitHub forwarding the old address
- [technical] Improved how much of your Claude usage your team spends: notes about your company and ongoing work and each teammate's standing notices now go once per conversation and again only after it is compacted or when they change; Stu's failed turns on RichOS's own reminders no longer wake Rich; Stu no longer gets a teammate's whole brief back each time he prepares or looks up a job
- [technical] Improved what Stu is told when RichOS refuses to start a teammate: the reason now names the job and its cause, such as who stopped it and when or the earlier request it repeats
- [technical] Fixed your team's commands running RichOS's own Python, Node and Git instead of yours, so your own Python packages were missing; RichOS's copies are still used where your Mac has only Apple's placeholders
- [technical] Fixed your team's commands slowly taking memory from your Mac that only a restart gave back: the Python, Git and Node that RichOS provides now start directly instead of through small scripts that set off a macOS memory leak
- [technical] Fixed commits by your team carrying a co-author line after you had turned that off in Claude Code's settings
- [technical] Fixed a teammate's work being paused or let through on the readings of the Claude account in use instead of the one it runs on during a switch and its usage still being counted to its old account after it moved
- [technical] Fixed the automatic Claude review of your team's work starting while their Claude usage was on hold; it now waits until the account it runs on has room
- [technical] Fixed Stu's ordinary messages to a teammate being refused when they mentioned a pause or holding something, such as "the pause button is misaligned"
- [technical] Fixed Stu's request to start a teammate being refused without a clear reason when RichOS's checks before the start took longer than 20 seconds
- [technical] Fixed a command Stu started with nohup not counting as running work, so an update or Quit did not wait for it and Stop did not end it
- [technical] Fixed pausing one teammate also freezing a shared build cache server, which hung other teammates' builds
- [technical] Fixed Stu's landing of finished work onto a release branch being refused when the repository's main folder was on another branch
- [technical] Fixed your team being refused in a repository protected by a land fence while it ran on an added Claude account
- [technical] Fixed finished teammates' folders and branches being left in your repositories when the conversation that started them had ended for good; the next check now cleans them up
- [technical] Fixed the cleanup of leftover files deleting a live conversation's working folder when its session had started on the 1st to the 9th of a month and reporting a folder that was already gone as a failed cleanup
- [technical] Fixed RichOS writing a second, ever-growing copy of each conversation's record on your Mac, which could reach hundreds of megabytes
- [technical] Fixed a Claude Code session in Terminal that uses RichOS's engine stopping and deleting work your team had in progress in the app on the same Mac
- [technical] Fixed the scheduled cleanup run by a RichOS engine installed from Terminal treating a live app conversation's own folder as leftover and telling every open Stu conversation about the same problem again and again; now one conversation is told and again only when the problem changes

## 1.2.4

[GitHub release](https://github.com/WebDevBooster/richos/releases/tag/v1.2.4)

- Fixed the new GitHub address RichOS moves to: it is github.com/RichSpark/RichOS, not github.com/RichCore/RichOS as version 1.2.3 said, so updates, bug reports and ideas, including from RichDoctor, keep working through the move with nothing for you to do

## 1.2.3

[GitHub release](https://github.com/WebDevBooster/richos/releases/tag/v1.2.3)

- Added file cards in the conversation: when Rich sends you a file from your Mac, it shows under his reply with its type, size and a PDF's page count; click it to open it in its usual app or use Show in Finder and a file since moved or deleted says so and offers Ask Rich again
- Added the same file cards on the phone page: tap one to bring the file over from your Mac and open it or save it when your phone cannot show it; files over 100 MB open only on the Mac
- Added Your instructions in Settings: write the rules Rich follows in every company or press Have Rich ask me and he asks you a few questions and writes them down; they apply from your next new conversation and rules he saves show as a Saved card under his reply
- Added Terminal setup in Settings: see the tool folders and settings RichOS read from your Terminal and press Read it again after you change them; it shows what changed and your team uses it from its next job
- Added a question the first time your team saves work in one of your folders and your Git setup has no name for you: type the name and email to put on your team's work or choose Use "RichOS" instead; only that save waits and you can change it later in Settings, Your name in Git
- Changed what Rich does with work left on hold or finished but not merged into your project: instead of asking you after 30 minutes whether to go ahead, he goes ahead, merges or drops it himself and asks you only about a decision that is truly yours
- Changed RichOS to keep finding its updates and sending your bug reports and ideas, including from RichDoctor, when it moves to its new GitHub address, github.com/RichCore/RichOS; there is nothing for you to do
- Improved Stu's reminder about a teammate's finished work that is not yet merged: it now comes as soon as he is free and every 30 minutes until the work is handled, instead of after about 12 hours
- Fixed Bust a bug and Request a feature never sending: an approved bug report now reaches RichOS on GitHub and an idea is posted under Ideas, with nothing to set up on your Mac
- Fixed messages sent close together, such as one typed and one spoken or sent from your phone, sometimes reaching Rich out of order
- Fixed a job sitting still after Stu added a new teammate for it; the new teammate now picks it up
- Fixed Rich saying he had saved or written something down when he had not: he is now told as he finishes and either saves it or tells you it was not saved
- [technical] Changed jobs that change only a project's changelog files so they get no automatic review while they run
- [technical] Changed the ready-made release notes writer on the teammate shelf to run on Opus instead of Sonnet
- [technical] Improved the check that reads each job before a teammate starts it: it now reads the whole job first and no longer turns a job back over a contradiction it misread or a setting it could not see
- [technical] Fixed RichOS leaving temporary files on your Mac after use, a Quit or a crash; it now removes them when it starts, when your team's jobs are done and when you quit
- [technical] Fixed Rich and Stu being told to run commands the app does not have when work was waiting on them; they are now told the app's own steps to resume, merge or continue it
- [technical] Fixed Stu being turned back at the end of a turn and writing extra replies after he had correctly closed a finished job or added a teammate for it
- [technical] Fixed a teammate's ordinary command being refused as a hidden shell command when a folder name in it started with a dash, as Claude's own temporary folders do

## 1.2.2

[GitHub release](https://github.com/WebDevBooster/richos/releases/tag/v1.2.2)

- Added RichDoctor, a small menu bar app that RichOS installs beside itself for reporting a RichOS problem even when RichOS will not open: describe what went wrong, add screenshots and read the exact report before you choose to send it
- Added Rich's and Stu's instructions and your own standing instructions as files in your RichOS folder: edit them and both follow the changes without a restart; Rich saves a "from now on" order there for you
- Added asking you before a later RichOS version updates Rich's or Stu's instructions that you changed, with a before and after that marks every edit; a copy you never changed is updated by itself
- Added connecting one project folder to more than one company in Connected project folders: RichOS tells you before you connect it and each folder shows which other companies have it
- Added the full set of skills RichOS ships to Rich, Stu and their teammates, such as copywriting, front-end design, browser testing and iPhone and Android app development
- Added memory for Rich and Stu, so what they learn carries into later conversations
- Added Rich telling you in his reply when work has been on hold for 30 minutes with nothing set to end it; he asks whether to go ahead or keep holding it until a date or event
- Changed the commands Rich and the team run to use your Mac's own setup: the tools and settings your Terminal has, plus your own Git name and saved Git sign-in for commits and pushes
- Changed merging finished work into your project to run the project's own merge checks, as a merge in Terminal does; a failed check merges nothing and its own words say why
- Changed how Rich and Stu work for you: Rich answers exactly what you asked, checks a result before saying it is done and never asks you to run a command; Stu has a new screen mocked up for you to choose before it is built
- Improved the work teammates do in your project folders: they follow each project's own instruction file, as they would in Terminal
- Improved Talk to Rich when it misses what you said: it asks you to say it again; if Rich was talking over you, it waits until he stops and keeps even a one-word reply
- Fixed Rename in a chat's menu doing nothing: the chat's own row now turns into a text field that saves with Enter and cancels with Esc; the sidebar, the chat header and the company overview all show the new title
- Fixed the first message typed right after reopening RichOS vanishing; messages sent before the conversation opens now reach Rich in the order you sent them
- Fixed Rich, Stu and their teammates stopping for good when the internet connection dropped; they now wait for it to come back and carry on where they stopped
- Fixed messages failing over and over with "This usually fixes itself" when no Claude account was signed in on your Mac or its sign-in had expired; RichOS now sends you to Settings, Claude accounts to sign in and a failure that repeats says what to check instead of asking you to send again
- Fixed Settings, Claude accounts saying "No reading yet" for an account that was not signed in; it now says Not signed in with a Sign in button and never offers Sign in to an account that is signed in
- Fixed Settings, Updates saying "RichOS could not prepare this update" when another update task was only busy; it now waits a moment and, if it is still busy, says so
- Fixed RichOS saying "RichOS could not open" when you opened it again while it was going back to the previous version
- Fixed Quit and stop the work leaving its jobs to resume at the next launch
- Fixed stopping a job leaving the commands Rich and Stu were running for it still going
- Fixed technical rows coming back into the conversation when you switched Technical view off just as a reply finished

## 1.2.1

[GitHub release](https://github.com/WebDevBooster/richos/releases/tag/v1.2.1)

- Added a "See what's new" link in Settings, Updates that opens the changelog in your default browser
- Added Haiku naming a new conversation for you
- Added the Oxford comma setting, which is off by default
- Added a Settings row and email display so you can tell which Claude account is which (Show email on Claude accounts)
- Added "+ New chat or company" and companies as sidebar section headings, with an open folder and an instant "+ New chat" tooltip
- Added the phone page listing a new conversation as soon as it starts
- Changed dictation's name to RichScribe
- Changed the account switch so it really moves Rich and Stu and the panel says where each one is
- Changed Rich's status line to say "Rich is thinking"
- Changed the "Under the hood" rows to say what is true now
- Changed the right-click menu so no browser items show anywhere and text fields offer only Cut, Copy, Paste and Select All
- Improved the phone page so it picks up where the stream left off and keeps its conversation list after a reconnect
- Improved the phone page to draw Rich's answers as formatted text, with code shown exactly as written
- Improved Rich's spoken turns so they keep every word over silence and room noise and always end
- Improved Rich's spoken times on the hour so they are said whole
- Improved the loading screen so Stop works there too
- Improved the Oxford comma rule, the Rich instructions and the overload handling so overloads are shown and workers share one overload clock
- Fixed tables and quotations not showing in every answer and a quotation now ends a table
- Fixed a phone question's answer landing in the wrong conversation, so it stays in the one it was sent from
- Fixed Stop not covering answers given on question cards and the card now shows the truth after Stop
- Fixed Stop not being remembered after a restart
- Fixed Escape not closing the open dialog, including the report over Connected folders
- Fixed Rich dropping "do it yourself" requests
- Fixed a PDF highlight appearing on right-click
- Fixed Rich's sentences being split by a queued notice
- Fixed a withdrawn question card showing an id
- Fixed Restore showing for words that were not Rich's own
- Fixed the "Voice is ready" line staying after the round button is learned
- Fixed Rich's spoken "On it!" so it is spoken right away

## 1.2.0

- Added working voice: setup downloads and checks the speech models, so Talk to Rich works on a fresh install
- Added spoken replies: Rich answers out loud in his own voice, ready as soon as the app is up
- Added Dictation: choose a function key, then speak to type in any app on your Mac (Settings, Dictation)
- Added Use Rich from your phone: pair a phone in Settings, check that six words match, then send Rich messages and voice notes from it and get notified when he answers
- Added question cards: when Rich needs an answer he asks on a card you answer by clicking, typing or speaking; other work keeps going meanwhile
- Added hiring: Rich can add teammates to your company; the home screen shows your team
- Added video watching: name a video and Rich downloads it and tells you what is in it
- Added the Output panel (⌘⇧O): every file a conversation produced, with previews, Open, Show in Finder, Save a copy and Add to chat
- Added pasting or dropping screenshots and files into a conversation
- Added Claude accounts: add more than one Claude subscription and RichOS moves the work to the next one before the current one runs out
- Added a Token spend screen that shows what Rich's work costs today, this week, this month and in total
- Added a Claude Code quota panel in Technical view
- Added a choice of model for Rich, separately for talking with you and for directing your team
- Added Connected folders in Settings: folders your team works in, each kept in Git from the start
- Added Bust a bug: Rich writes a bug report with you and posts it as a GitHub issue once you approve it
- Added Request a feature, directly under Bust a bug, posted as a GitHub discussion
- Added an optional switch that lets Codex review your team's work in progress
- Added a short first-run interview in a conversation called Onboarding, so Rich learns about your business
- Added Go back to the previous version: one press after an update returns to the version you had
- Added right-clicking a conversation in the sidebar to rename, pin or archive it
- Added ⌘⇧S to hide and show the sidebar
- Changed all settings to live in one Settings panel
- Changed the app to follow your Mac's light or dark appearance unless you pick one
- Changed the app background to a subtle speckled texture in both themes
- Changed closing the window to keep Rich's work running; Quit tells you first when work would stop
- Changed background jobs to finish and report back on their own
- Changed updates to install without an administrator password, wait until no work is running, then relaunch by themselves with your window, conversation and draft kept
- Improved Talk to Rich so you can pause naturally while speaking; every word is kept
- Improved how quickly Rich's first reply arrives after you send a message
- Improved Stop so it also ends a reply Rich is speaking
- Improved Escape so it closes popups and dialogs
- Improved work that needs the screen: it waits while your Mac is locked and carries on when you unlock it
- Fixed one damaged saved record stopping the app before its window opened
- Fixed a message typed while Rich was busy being dropped
- Fixed a sent message briefly disappearing from the conversation
- Fixed Claude Code not being found when it was installed with Homebrew or npm
- Fixed the version on screen not matching the running app
- Fixed the window opening larger than the screen it opens on
- Fixed scroll bars not following the light or dark theme
- Fixed the conversation leaving the newest message when the window is resized
- Fixed a pin, archive or rename that could not be saved still looking saved

## 1.0.2

- Fixed the setup sheet closing into an app that could do nothing; answers now read as prose instead of showing asterisks

## 1.0.1

- Fixed the first message on a fresh install; voice no longer pretends to listen; the window opens at its designed size

## 1.0.0

- First public release, for Apple Silicon Macs: you talk to Rich by typing (voice was not available yet)
