package dev.richos.android.core

import dev.richos.android.core.dev.DevRequest
import dev.richos.android.core.dev.DevRuntime
import dev.richos.android.core.dev.TransportMode
import java.io.File
import dev.richos.android.core.dev.Fixtures
import dev.richos.android.core.protocol.Row
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.*
import kotlinx.serialization.json.*
import kotlin.test.*

class PhoneChatsTest {
    private val vectors = Json.parseToJsonElement(File(System.getProperty("richos.conformance"), "chats-and-jobs.json").readText()).jsonObject
    private val hello = JsonObject(vectors.getValue("hello").jsonObject + mapOf("capabilities" to JsonArray(vectors.getValue("capabilities").jsonObject.keys.map(::JsonPrimitive))))
    private suspend fun RichCore.frame(name: String, body: JsonElement) =
        dispatch(Action.Receive("event: $name\ndata: $body\n\n"))

    @Test fun pagedHelloMatchesTheSignedStreamAndKeepsTheLiveRow() = runTest {
        val page = vectors.getValue("hello_limit").jsonObject
        val dev = DevRuntime.create()
        dev.execute(DevRequest.Fixture("offline"))
        val core = dev.core
        core.frame("hello", hello)
        val state = core.dispatch(Action.SelectThread("thr_catalog"))
        val loaded = state.copy(chats = state.chats.copy(loaded = state.threads.map { it.id }.toSet()))
        assertEquals(page.getValue("request").jsonObject.getValue("target").jsonPrimitive.content,
            ConnectionOwner.eventsPath(loaded.copy(streamCursor = null)))
        assertEquals(page.getValue("resume").jsonObject.getValue("target").jsonPrimitive.content,
            ConnectionOwner.eventsPath(loaded.copy(streamCursor = 413)))
        val frame = page.getValue("frame").jsonObject
        core.frame(frame.getValue("event").jsonPrimitive.content, frame.getValue("data"))
        assertEquals((2901L..3000L).toList(), core.state.messages.map { it.cursor })
        assertTrue(core.state.olderAvailable)
        assertFalse(core.state.messages.last().complete)
        assertFalse("thr_catalog" in core.state.chats.loaded)
    }

    @Test fun listAndRecentComeFromTheMacAndSurviveRestart() = runTest {
        val dev = DevRuntime.create()
        dev.execute(DevRequest.Fixture("offline"))
        dev.core.frame("hello", hello)
        assertEquals(listOf("thr_lease", "thr_catalog", "thr_invoice"), dev.core.state.threads.map { it.id })
        dev.core.frame("recent", vectors.getValue("recent").jsonObject.getValue("frame").jsonObject.getValue("data"))
        dev.execute(DevRequest.Restart)
        val state = dev.core.dispatch(Action.SelectThread("thr_catalog"))
        assertTrue(state.olderAvailable)
        assertEquals("I sent the order to Dana Whitlock.", state.messages.single().text)
    }

    @Test fun notesAndReadingPlacesStayWithEachChat() = runTest {
        val dev = DevRuntime.create()
        dev.execute(DevRequest.Fixture("offline"))
        val (a, b) = dev.core.state.threads
        dev.core.dispatch(Action.SelectThread(a.id))
        dev.core.dispatch(Action.Compose("private"))
        dev.core.dispatch(Action.RememberReading(ReadingAnchor("row", 27)))
        assertEquals("", dev.core.dispatch(Action.SelectThread(b.id)).draft)
        dev.core.dispatch(Action.Compose("second"))
        dev.execute(DevRequest.Restart)
        val first = dev.core.dispatch(Action.SelectThread(a.id))
        assertEquals("private", first.draft)
        assertEquals(27, first.readingAnchor?.offset)
        assertEquals("second", dev.core.dispatch(Action.SelectThread(b.id)).draft)
    }

    @Test fun recordingStaysWithItsChatAcrossThePenAndNotification() = runTest {
        val dev = DevRuntime.create()
        dev.execute(DevRequest.Fixture("offline"))
        val core = dev.core
        core.frame("hello", JsonObject(hello + ("capabilities" to JsonArray(listOf("chats", "voice", "text").map(::JsonPrimitive)))))
        core.dispatch(Action.SelectThread("thr_catalog"))
        core.dispatch(Action.MicrophonePermission(Microphone.GRANTED))
        val now = dev.export().now
        core.dispatch(Action.VoiceStartLocked("catalog", 360.0, now - 3000))
        assertEquals(VoicePhase.LOCKED, core.state.voice?.phase)
        core.dispatch(Action.NewChat("lumen"))
        assertNull(core.state.voice)
        assertTrue(core.state.keptRecordings.isEmpty())
        core.dispatch(Action.SendKept("catalog"))
        assertTrue(core.state.outbox.isEmpty())
        val local = core.state.selectedThreadId!!
        core.dispatch(Action.VoiceStartLocked("second", 360.0, now - 2000))
        core.dispatch(Action.OpenedFromNotification("row", "thr_catalog"))
        assertNull(core.state.voice)
        assertEquals("catalog", core.state.keptRecordings.single().id)
        core.dispatch(Action.SendKept("catalog"))
        assertEquals("thr_catalog", core.state.outbox.single().threadId)
        dev.execute(DevRequest.Restart)
        dev.core.dispatch(Action.SelectThread(local))
        assertEquals("second", dev.core.state.keptRecordings.single().id)
        dev.core.dispatch(Action.ShowChats)
        assertTrue(dev.core.state.threads.any { it.id == local })
    }

    @Test fun companyMustBeChosenAndSurvivesOffline() = runTest {
        val dev = DevRuntime.create()
        dev.execute(DevRequest.Fixture("offline"))
        dev.core.frame("hello", hello)
        dev.core.dispatch(parseAction("""{"type":"new-chat"}"""))
        dev.core.dispatch(Action.Compose("Lease"))
        assertFailsWith<CoreError> { dev.core.dispatch(Action.Send) }
        assertTrue(dev.core.state.outbox.isEmpty())
        dev.core.dispatch(parseAction("""{"type":"choose-company","id":"lumen"}"""))
        dev.core.dispatch(Action.Send)
        dev.execute(DevRequest.Restart)
        val request = Json.parseToJsonElement(dev.core.state.outbox.single().wire!!).jsonObject
        assertEquals("lumen", request["company_id"]?.jsonPrimitive?.content)
        assertNull(request["thread_id"])
        assertEquals("new_chat", request["kind"]?.jsonPrimitive?.content)
    }

    @Test fun shareUsesTheNamedCompanyAndChatAfterSwitching() = runTest {
        val core = DevRuntime.create().core
        core.frame("hello", hello)
        val chosen = core.dispatch(Action.SelectThread("thr_catalog")).shareDestination!!
        core.dispatch(Action.SelectThread("thr_lease"))
        core.dispatch(Action.Compose("Keep my draft"))
        val state = core.dispatch(Action.Share("one", chosen.id, "shared", companyId = chosen.companyId))
        assertEquals("thr_catalog", state.outbox.single().threadId)
        assertEquals("Keep my draft", state.draft)
        assertFailsWith<CoreError> {
            core.dispatch(Action.Share("two", chosen.id, "wrong company", companyId = "elsewhere"))
        }
    }

    private suspend fun RichCore.openLease() {
        frame("hello", JsonObject(hello + mapOf(
            "capabilities" to JsonArray(listOf("text", "chats", "attachments").map(::JsonPrimitive)),
            "attachment_limits" to JsonObject(emptyMap()),
            "thread_id" to JsonPrimitive("thr_lease"),
        )))
        dispatch(Action.SelectThread("thr_lease"))
    }

    private suspend fun RichCore.event(name: String, json: String) = frame(name, Json.parseToJsonElement(json))

    private suspend fun withReply(thread: String, text: String): RichCore {
        val doc = Fixtures.fixture("offline")
        val rows = listOf(Row("reply", thread, 1, "rich", text = text))
        return DevRuntime.create(doc.copy(mac = doc.mac.copy(history = mapOf(thread to rows)))).core
    }

    @Test fun replyFinishesBehindAnUnsentNewChat() = runTest {
        val core = withReply("thr_lease", "Unit 4B")
        core.openLease()
        core.dispatch(Action.Network(true))
        core.event("message", """{"id":"reply","thread_id":"thr_lease","cursor":11,"role":"rich","complete":false}""")
        core.dispatch(Action.NewChat("north"))
        core.dispatch(Action.Compose("draft"))
        core.event("delta", """{"message_id":"reply","thread_id":"thr_lease","cursor":11,"text":"Unit"}""")
        core.event("message", """{"id":"reply","thread_id":"thr_lease","cursor":11,"role":"rich","text":"Unit 4B","complete":true}""")
        assertTrue(Transcript.of(core.state).isEmpty())
        assertEquals("draft", core.state.draft)
        val pages = launch { core.refreshChats() }
        testScheduler.advanceUntilIdle()
        pages.cancel()
        val lease = core.dispatch(Action.SelectThread("thr_lease"))
        assertEquals("Unit 4B", Transcript.of(lease).single().text)
        assertTrue(lease.messages.single().complete)
    }

    @Test fun sentJustBeforeThePenAppearsOnlyOnceAfterTheEcho() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        core.dispatch(Action.Compose("once"))
        core.dispatch(Action.Send)
        val id = core.state.outbox.single().clientId
        core.dispatch(Action.NewChat("lumen"))
        core.dispatch(Action.Network(true))
        core.event("message", """{"id":"row","client_id":"$id","thread_id":"thr_lease","cursor":1,"role":"ceo","text":"once"}""")
        assertTrue(Transcript.of(core.state).isEmpty())
        assertEquals("thr_lease", dev.export().receipts.single().threadId)
        assertEquals(listOf(id), dev.export().calls)
        assertEquals("once", Transcript.of(core.dispatch(Action.SelectThread("thr_lease"))).single().text)
    }

    private val file = Attachment("file", "note.pdf", "application/pdf", 4, "a".repeat(64))

    @Test fun unboundChatIsAnExactShareTarget() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        core.event("chats", """{"chats":[{"id":"unbound","title":"Notes"}]}""")
        val shown = core.dispatch(Action.SelectThread("unbound")).shareDestination
        assertEquals("unbound", shown?.id)
        core.dispatch(Action.OpenedFromNotification("row", "thr_catalog"))
        core.dispatch(Action.Share("shared", "unbound", "For these notes"))
        assertEquals("unbound", core.state.outbox.single().threadId)
        assertEquals("thr_catalog", core.state.selectedThreadId)
    }

    @Test fun theCompanyGoesOnTheNamedDraftEvenAfterANotification() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        val local = core.dispatch(Action.NewChat(null)).selectedThreadId!!
        core.dispatch(Action.Compose("My draft"))
        assertEquals(local, core.state.shareDestination?.id)
        assertFailsWith<CoreError> { core.dispatch(Action.Share("file", local, "", listOf(file))) }
        core.dispatch(Action.OpenedFromNotification("row", "thr_catalog"))
        core.dispatch(Action.Share("file", local, "Caption", companyId = "lumen"))
        assertEquals("thr_catalog", core.state.selectedThreadId)
        assertEquals("My draft", core.dispatch(Action.SelectThread(local)).draft)
        assertEquals("lumen", core.state.currentChat?.companyId)
        assertEquals(local, core.state.outbox.single().threadId)
        assertEquals("lumen", core.state.outbox.single().startCompany)
        dev.execute(DevRequest.Restart)
        dev.core.dispatch(Action.Network(true))
        assertEquals("My draft", dev.core.state.draft)
        assertEquals("thr_file", dev.core.state.selectedThreadId)
    }

    @Test fun sharingIntoAWaitingChatFollowsItsFirstMessage() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        val local = core.dispatch(Action.NewChat("den")).selectedThreadId!!
        core.dispatch(Action.Compose("First"))
        core.dispatch(Action.Send)
        core.dispatch(Action.Compose("Later"))
        assertEquals(local, core.state.shareDestination?.id)
        core.dispatch(Action.Share("share", local, "Second", companyId = "den"))
        assertEquals(listOf("den", null), core.state.outbox.map { it.startCompany })
        core.dispatch(Action.Network(true))
        assertEquals(2, dev.export().receipts.size)
        assertEquals(core.state.selectedThreadId, dev.export().receipts.last().threadId)
        assertEquals("Later", core.state.draft)
    }

    @Test fun newChatFromTheSheetDoesNotTakeOverAnOpenDraft() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        val local = core.dispatch(Action.NewChat("den")).selectedThreadId!!
        core.dispatch(Action.Compose("Leave here"))
        core.dispatch(Action.Share("share", null, "Separate", companyId = "den"))
        assertNotEquals(local, core.state.outbox.single().threadId)
        assertEquals(local, core.state.selectedThreadId)
        assertEquals("Leave here", core.state.draft)
    }

    @Test fun firstReceiptWhileSharingKeepsTheSameDestination() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        val local = core.dispatch(Action.NewChat("den")).selectedThreadId!!
        core.dispatch(Action.Compose("First"))
        core.dispatch(Action.Send)
        core.dispatch(Action.Network(true))
        val accepted = core.state.selectedThreadId!!
        assertNotEquals(local, accepted)
        core.dispatch(Action.OpenedFromNotification("row", "thr_catalog"))
        core.dispatch(Action.Share("share", local, "Next", companyId = "den"))
        assertEquals(accepted, dev.export().receipts.last().threadId)
        assertEquals("thr_catalog", core.state.selectedThreadId)
    }

    @Test fun leavingAnEmptyNewChatKeepsTheLastChatForSharing() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        core.dispatch(Action.SelectThread("thr_catalog"))
        assertEquals("thr_catalog", core.dispatch(Action.ShowChats).shareDestination?.id)
        core.dispatch(Action.NewChat(null))
        dev.execute(DevRequest.Restart)
        assertEquals("thr_catalog", dev.core.dispatch(Action.ShowChats).shareDestination?.id)
    }

    @Test fun leavingJustSpacesDoesNotKeepADiscardedChatDraft() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        val local = core.dispatch(Action.NewChat(null)).selectedThreadId
        core.dispatch(Action.Compose("  "))
        val list = core.dispatch(Action.ShowChats)
        assertEquals("thr_lease", list.shareDestination?.id)
        assertFalse(local in list.chats.drafts)
    }

    @Test fun anEmptyNewChatCannotRestoreAChatTheMacRemoved() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        core.dispatch(Action.NewChat("den"))
        core.event("chats", """{"gone":["thr_lease"]}""")
        assertNull(core.dispatch(Action.ShowChats).shareDestination)
        assertTrue(core.state.shareChats.any { it.id == "thr_catalog" })
    }

    @Test fun aDraftOrWaitingFirstMessageRemainsTheDestinationFromTheList() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        val local = core.dispatch(Action.NewChat("den")).selectedThreadId
        core.dispatch(Action.Compose("First"))
        assertEquals(local, core.dispatch(Action.ShowChats).shareDestination?.id)
        core.dispatch(Action.SelectThread(local!!))
        core.dispatch(Action.Send)
        assertEquals(local, core.dispatch(Action.ShowChats).shareDestination?.id)
    }

    @Test fun aMissingOrArchivedChatDoesNotChooseAnotherDestination() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        core.event("chats", """{"chats":[{"id":"thr_lease","title":"Lease","company_id":"lumen","archived":true}]}""")
        assertNull(core.state.shareDestination)
        assertFailsWith<CoreError> { core.dispatch(Action.Share("x", "thr_lease", "private", companyId = "lumen")) }
        core.event("chats", """{"gone":["thr_lease"]}""")
        assertNull(core.state.shareDestination)
        assertTrue(core.state.outbox.isEmpty())
    }

    @Test fun firstShareWaitsForItsCompanyAndMakesOneChat() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.frame("hello", JsonObject(hello + ("chats" to JsonArray(emptyList()))))
        assertTrue(core.state.threads.isEmpty())
        fun share(company: String?) = parseAction("""{"type":"share","clientId":"first","threadId":null,"text":"Start here","companyId":${JsonPrimitive(company)}}""")
        assertFailsWith<CoreError> { core.dispatch(share(null)) }
        assertFailsWith<CoreError> { core.dispatch(share("removed")) }
        assertTrue(core.state.threads.isEmpty())
        assertTrue(core.state.outbox.isEmpty())
        core.dispatch(share("lumen"))
        dev.execute(DevRequest.Restart)
        val queued = dev.core.state.outbox.single()
        assertEquals("lumen", queued.startCompany)
        assertEquals("lumen", dev.core.state.threads.single().companyId)
        assertEquals(queued.threadId, dev.core.state.threads.single().id)
        assertNull(dev.core.state.selectedThreadId)
        dev.core.dispatch(Action.Network(true))
        assertEquals(listOf("first"), dev.export().calls)
        assertEquals("thr_first", dev.core.state.threads.single().id)
    }

    @Test fun newChatShareWithFileLeavesTheNotificationChatAndDraftAlone() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        core.dispatch(Action.OpenedFromNotification("row", "thr_catalog"))
        core.dispatch(Action.Compose("unsent"))
        core.dispatch(Action.Share("photo", null, "edited caption", listOf(file), "den"))
        val queued = core.state.outbox.single()
        assertEquals("thr_catalog", core.state.selectedThreadId)
        assertEquals("unsent", core.state.draft)
        assertEquals("den", queued.startCompany)
        assertEquals("edited caption", queued.text)
        assertEquals(listOf(file), queued.attachments)
        assertFalse("thread_id" in Json.parseToJsonElement(queued.wire!!).jsonObject)
        assertEquals("thr_catalog", core.state.shareDestination?.id)
    }

    @Test fun sharesLeaveTheOpenNewChatAlone() = runTest {
        val core = DevRuntime.create().core
        core.openLease()
        core.dispatch(Action.NewChat("north"))
        core.dispatch(Action.Compose("draft"))
        core.dispatch(Action.Share("t", "thr_lease", "words", companyId = "lumen"))
        core.dispatch(Action.Share("f", "thr_lease", "note", listOf(file), "lumen"))
        assertEquals("draft", core.state.draft)
        assertTrue(Transcript.of(core.state).isEmpty())
        assertEquals(listOf("thr_lease", "thr_lease"), core.state.outbox.map {
            Json.parseToJsonElement(it.wire!!).jsonObject.getValue("thread_id").jsonPrimitive.content
        })
        val lease = core.dispatch(Action.SelectThread("thr_lease"))
        assertEquals(listOf("words", "note"), Transcript.of(lease).map { it.text })
    }

    @Test fun anotherChatsLiveReplyIsThereWhenOpenedOffline() = runTest {
        val core = withReply("thr_catalog", "Delivered.")
        core.openLease()
        core.dispatch(Action.Network(true))
        core.frame("recent", vectors.getValue("recent").jsonObject.getValue("frame").jsonObject.getValue("data"))
        core.event("message", """{"id":"reply","thread_id":"thr_catalog","cursor":13,"role":"rich","text":"Delivered."}""")
        core.event("chats", """{"chats":[{"id":"thr_catalog","title":"Spring catalog reorder","company_id":"north","last_at":"2026-12-29T16:00:00Z","last_words":"Delivered.","state":"new"}]}""")
        val pages = launch { core.refreshChats() }
        testScheduler.advanceUntilIdle()
        pages.cancel()
        core.dispatch(Action.Network(false))
        assertTrue(Transcript.of(core.state).isEmpty())
        val catalog = core.dispatch(Action.SelectThread("thr_catalog"))
        assertEquals("Delivered.", Transcript.of(catalog).last().text)
    }

    @Test fun removingARefusedFirstMessageLetsTheNextOneCreateTheChat() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.openLease()
        core.dispatch(Action.Network(true))
        core.dispatch(Action.NewChat("lumen"))
        // The test transport refuses attachments permanently and accepts text.
        core.dispatch(Action.SendAttachments(listOf(file)))
        val refused = core.state.outbox.single()
        assertEquals(OutboxState.BLOCKED, refused.state)
        core.dispatch(Action.Discard(refused.clientId))
        core.dispatch(Action.ChooseCompany("north"))
        core.dispatch(Action.Compose("replacement"))
        val state = core.dispatch(Action.Send)
        assertTrue(state.outbox.isEmpty())
        assertEquals("north", state.currentChat?.companyId)
        assertFalse(state.currentChat!!.local)
        assertEquals("replacement", dev.export().receipts.single().text)
    }

    @Test fun everyListChangeIsIdempotent() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        for (case in vectors.getValue("chats_frame").jsonObject.getValue("cases").jsonArray) {
            core.frame("hello", hello)
            val frame = case.jsonObject.getValue("mac_outcome").jsonObject.getValue("frame")
            if (frame != JsonNull) repeat(2) { core.frame("chats", frame) }
            val after = case.jsonObject.getValue("after").jsonObject
            val entries = after.getValue("chats").jsonArray.map { it.jsonObject }
            assertEquals(entries.map { it["id"]!!.jsonPrimitive.content }.toSet(), core.state.threads.map { it.id }.toSet())
            assertEquals(after["companies"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content }, core.state.chats.companies.map { it.name })
            for (row in entries) {
                val chat = core.state.threads.single { it.id == row["id"]!!.jsonPrimitive.content }
                assertEquals(row["state"]!!.jsonPrimitive.contentOrNull, chat.state)
                assertEquals(row["last_words"]!!.jsonPrimitive.contentOrNull, chat.lastWords)
                if (!chat.titled) assertEquals("New chat", chat.name)
            }
        }
    }

    @Test fun lostReceiptAndTwoOfflineMessagesMakeOneChat() = runTest {
        val dev = DevRuntime.create()
        val core = dev.core
        core.frame("hello", hello)
        core.dispatch(Action.NewChat("lumen"))
        repeat(2) {
            core.dispatch(Action.Compose("message $it"))
            core.dispatch(Action.Send)
        }
        assertFailsWith<CoreError> { core.dispatch(Action.ChooseCompany("north")) }
        dev.execute(DevRequest.SetTransport(TransportMode.LOSE_ACK))
        core.dispatch(Action.Network(true))
        dev.execute(DevRequest.Restart)
        val state = dev.core.dispatch(Action.Retry)
        assertTrue(state.outbox.isEmpty(), state.outbox.toString())
        assertTrue(state.selectedThreadId!!.startsWith("thr_"))
        assertEquals(state.selectedThreadId, dev.export().receipts.last().threadId)
        assertEquals(listOf("message 0", "message 1"), state.sent.map { it.text })
    }

    @Test fun wireExamplesForEveryFirstMessage() {
        val cases = vectors.getValue("new_chat").jsonObject.getValue("requests").jsonArray.map { it.jsonObject["request"]!!.jsonObject }
        fun body(i: Int) = cases[i]["body"]!!.jsonObject["utf8"]!!.jsonPrimitive.content
        val at = "2026-12-29T15:12:00.000Z"
        assertEquals(body(0), Wire.newChat("01JCHATS0000000000000000N1", "lumen", "Draft the lease reply", at))
        assertEquals(cases[3]["target"]!!.jsonPrimitive.content, Wire.voicePath("01JCHATS0000000000000000N4", "", 2.0, at, "lumen"))
        val files = Json.parseToJsonElement(body(4)).jsonObject["attachments"]!!.jsonArray.map {
            Attachment(it.jsonObject["id"]!!.jsonPrimitive.content, "file", "", 1, it.jsonObject["sha256"]!!.jsonPrimitive.content)
        }
        assertEquals(body(4), Wire.attachments("01JCHATS0000000000000000N5", "", "The signed lease", files, at, "lumen"))
    }
}
