package dev.richos.android.core

import dev.richos.android.core.dev.*
import dev.richos.android.core.protocol.*
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import kotlinx.serialization.json.*
import kotlin.test.*

@OptIn(ExperimentalCoroutinesApi::class)
class ChatRefreshTest {
    private val a = "thr_a"
    private val b = "thr_b"
    private fun at(n: Int) = isoMillis(Fixtures.EPOCH + n * 1000L)
    private fun row(t: String, n: Int, text: String = "m$n") = Row("$t-$n", t, n.toLong(), "rich", text = text, createdAt = at(n))
    private val mac = mutableMapOf(a to listOf(row(a, 1)), b to (1..3).map { row(b, it) })
    private var needsYou = false
    private var jobChat: String? = null
    private val gets = mutableListOf<String>()
    private var failOnce = false
    private var failed: String? = null
    private var legacyPages = false
    private var requestMs = 100L
    private var openingMs = 0L
    private var saved = Session()
    private var deliver: (suspend (ByteArray) -> Unit)? = null
    private var writing: CompletableDeferred<Unit>? = null
    private var lastPath = ""
    private var fullHello = false
    private val openings = mutableListOf<Int>()
    private val live = kotlinx.coroutines.channels.Channel<String>(kotlinx.coroutines.channels.Channel.UNLIMITED)

    private fun json(rows: List<Row>) = Json.encodeToJsonElement(kotlinx.serialization.builtins.ListSerializer(Row.serializer()),
        if (!legacyPages) rows else rows.map { it.copy(complete = true, state = "complete") })
    private fun list() = buildJsonArray { for ((id, rows) in mac) add(buildJsonObject {
        val text = rows.last { it.kind == "text" }
        put("id", id); put("title", id); put("last_at", text.createdAt); put("last_words", text.text)
        if (!id.startsWith("call:")) put("company_id", "north")
        put("state", when {
            id == jobChat && needsYou -> "needs_you"
            id == jobChat || rows.any { !it.complete } -> "working"
            id.startsWith("call:") -> "needs_you"
            else -> "new"
        }) }) }
    private fun hello(t: String, path: String) = "id: 900\nevent: hello\ndata: " + buildJsonObject {
        put("challenge", "c"); put("thread_id", t); put("capabilities", JsonArray(listOf("text", "chats").map(::JsonPrimitive)))
        put("companies", buildJsonArray { add(buildJsonObject { put("id", "north"); put("name", "North") }) })
        put("chats", list())
        val rows = mac.getValue(t)
        put("latest_cursor", rows.size)
        if (!fullHello && "hello_limit=100" in path) {
            put("more", rows.size > 100)
            put("messages", json(rows.takeLast(100)))
        } else put("messages", json(rows))
    } + "\n\n"

    private val http = object : Http {
        override suspend fun send(request: HttpRequest): HttpResponse {
            val q = request.url.substringAfter('?', "").split('&').associate { it.substringBefore('=') to it.substringAfter('=', "") }
            val t = q["thread_id"]; val before = q["before"]?.toLongOrNull()
            if (t == null || before == null) return HttpResponse(404, mapOf("x-richos-challenge" to "c"), ByteArray(0))
            gets += t
            if (failOnce) {
                failOnce = false
                failed = t
                throw java.io.IOException("dropped read")
            }
            val older = mac.getValue(t).filter { it.cursor < before }; val page = older.takeLast(50)
            delay(requestMs)
            return HttpResponse(200, mapOf("x-richos-challenge" to "c"), buildJsonObject { put("messages", json(page)); put("more", older.size > page.size) }.toString().toByteArray())
        }
    }
    private val keys = object : DeviceKeys {
        override suspend fun publicPoint(origin: String) = DevKeys.point
        override suspend fun sign(origin: String, data: ByteArray) = DevKeys.sign(data)
        override suspend fun delete(origin: String) = Unit
    }
    private val stream = EventStream { request, onOpen, onBytes ->
        val path = request.url.substringAfter(Fixtures.ORIGIN).substringBefore("&auth=")
        val t = Regex("thread_id=([^&]+)").find(path)!!.groupValues[1]
        lastPath = path
        delay(openingMs)
        onOpen(200)
        onBytes(hello(t, path).toByteArray().also { openings += it.size })
        if ("recent=20" in path) for ((id, rows) in mac) if (id != t) onBytes(("event: recent\ndata: " + buildJsonObject {
            put("thread_id", id); put("messages", json(rows.takeLast(30))); put("more", rows.size > 30) } + "\n\n").toByteArray())
        deliver = onBytes
        for (frame in live) onBytes(frame.toByteArray())
    }
    private suspend fun TestScope.core() = RichCore.open(Ports(
        storage = object : OutboxStorage {
            override suspend fun all() = emptyList<OutboxItem>()
            override suspend fun put(item: OutboxItem) = Unit
            override suspend fun remove(clientId: String) = Unit
        },
        session = object : SessionStore {
            override suspend fun read() = saved
            override suspend fun write(session: Session) { writing?.await(); saved = session }
        },
        transport = null, clock = Clock { Fixtures.EPOCH + testScheduler.currentTime }, ids = IdSource { "x" }, http = http, keys = keys))

    private fun TestScope.owner(core: RichCore) = ConnectionOwner(core, MacApi(http, keys), stream).also { o -> backgroundScope.launch { o.run() } }

    /** First opening: both chats are on the phone, A is open. */
    private suspend fun TestScope.paired(): Pair<RichCore, ConnectionOwner> {
        val offline = Fixtures.fixture("offline").session
        saved = offline.copy(threads = listOf(ConversationThread(a, a)), selectedThreadId = a, cache = emptyMap(), olderAvailable = emptyMap(), capabilities = listOf("chats"), chats = Chats(enabled = true))
        val core = core(); val owner = owner(core)
        advanceTimeBy(5_000); runCurrent()
        // Once more, answered with a hello (the Mac restarted). Nothing live follows, so the next
        // opening sends no `since`, and the Mac always answers that with a hello (stream.rs replay_after_marked).
        owner.backgrounded(); advanceTimeBy(1_000); owner.foregrounded(); advanceTimeBy(5_000); runCurrent()
        assertNull(core.state.streamCursor)
        return core to owner
    }
    private fun RichCore.words() = state.messages.map { it.text }

    @Test fun oldFrameWaitingForTheSelectionWriteCannotResumeTheNewChat() = runTest {
        val (core, _) = paired()
        writing = CompletableDeferred()
        launch { core.dispatch(Action.SelectThread(b)) }
        runCurrent()
        // The network callback can resume as soon as the write unlocks, before
        // the collector on the other dispatcher has canceled the old socket.
        launch(UnconfinedTestDispatcher(testScheduler)) {
            deliver!!(ev("delta", 505, buildJsonObject {
                put("message_id", "$b-3"); put("thread_id", b); put("text", "live")
            }).toByteArray())
        }
        runCurrent()
        writing!!.complete(Unit)
        runCurrent()
        assertTrue("thread_id=$b" in lastPath && "since=" !in lastPath, lastPath)
    }

    /** Open the app, tap B while the line is still opening. */
    @Test fun tappingAnotherChatBeforeTheHello() = runTest {
        val (core, owner) = paired()
        owner.backgrounded(); advanceTimeBy(1_000)
        mac[b] = (1..5).map { row(b, it) }          // Rich wrote m4 and m5 in B meanwhile
        openingMs = 1_500; gets.clear()
        owner.foregrounded(); advanceTimeBy(700); runCurrent()
        core.dispatch(Action.SelectThread(b))        // 0.7 s after the app came up
        advanceTimeBy(60_000); runCurrent()
        assertTrue(gets.isEmpty())
        assertEquals(listOf("m1", "m2", "m3", "m4", "m5"), core.words())
    }

    /** Reading far back in the open chat, a glance at another app, one new reply meanwhile. */
    @Test fun readingFarBackAndOneNewReply() = runTest {
        mac[a] = (1..300).map { row(a, it) }
        val (core, owner) = paired()
        core.dispatch(Action.LoadOlder); core.dispatch(Action.LoadOlder)
        core.dispatch(Action.RememberReading(ReadingAnchor("$a-120", 0)))
        owner.backgrounded(); advanceTimeBy(1_000)
        mac[a] = (1..301).map { row(a, it) }
        owner.foregrounded(); advanceTimeBy(5_000); runCurrent()
        assertTrue(core.state.messages.any { it.id == "$a-120" })
    }

    @Test fun returnToAnAnchorBeyondANonOverlappingPage() = runTest {
        mac[a] = (1..40).map { row(a, it) }
        val (core, owner) = paired()
        val anchor = ReadingAnchor("$a-20", 17)
        core.dispatch(Action.RememberReading(anchor))
        owner.backgrounded(); advanceTimeBy(1_000)
        mac[a] = (1..200).map { row(a, it) }
        owner.foregrounded(); advanceTimeBy(5_000); runCurrent()
        assertEquals(anchor, core.state.readingAnchor)
        assertEquals((1L..200L).toList(), core.state.messages.map { it.cursor })
    }

    private fun ev(name: String, id: Int, body: JsonElement) = "id: $id\nevent: $name\ndata: $body\n\n"

    /** A is open and nothing is touched. Rich writes one 30-second answer in B, a few words every 100 ms. */
    @Test fun anAnswerBeingWrittenInAnotherChat() = runTest {
        val (core, _) = paired()
        gets.clear()
        val start = row(b, 4, "").copy(state = "streaming", complete = false, cursor = 901)
        live.send(ev("message", 901, Json.encodeToJsonElement(Row.serializer(), start)))
        var text = ""
        repeat(300) { text += "word$it "
            mac[b] = (1..3).map { row(b, it) } + row(b, 4, text)   // the ledger holds the words so far
            live.send(ev("delta", 901, buildJsonObject { put("message_id", "$b-4"); put("thread_id", b); put("cursor", 901); put("text", "word$it ") }))
            advanceTimeBy(100) }
        val during = gets.size
        live.send(ev("message", 901, Json.encodeToJsonElement(Row.serializer(), row(b, 4, text).copy(cursor = 901))))
        advanceTimeBy(10_000); runCurrent()
        assertEquals(0, during)
        assertEquals(listOf(b), gets)
    }

    /** Reading 70 messages back in A, over to B, one reply comes in A, back to A. */
    @Test fun readingPlaceAfterVisitingAnotherChat() = runTest {
        mac[a] = (1..100).map { row(a, it) }
        val (core, _) = paired()
        core.dispatch(Action.RememberReading(ReadingAnchor("$a-30", 0)))
        core.dispatch(Action.SelectThread(b)); advanceTimeBy(2_000)
        mac[a] = (1..101).map { row(a, it) }
        live.send(ev("message", 950, Json.encodeToJsonElement(Row.serializer(), row(a, 101).copy(cursor = 950))))
        advanceTimeBy(5_000)
        core.dispatch(Action.SelectThread(a)); advanceTimeBy(5_000); runCurrent()
        assertTrue(core.state.messages.any { it.id == "$a-30" })
    }

    @Test fun switchingWhileConnectingLeavesOnlyTheLastChat() = runTest {
        val (core, _) = paired()
        openingMs = 1500
        val before = core.words()
        mac[b] = mac.getValue(b) + row(b, 4, "Working").copy(complete = false)
        core.dispatch(Action.SelectThread(b))
        assertEquals(listOf("m1", "m2", "m3"), core.words())
        advanceTimeBy(700)
        core.dispatch(Action.SelectThread(a))
        assertEquals(before, core.words())
        advanceTimeBy(700)
        core.dispatch(Action.SelectThread(b))
        advanceTimeBy(1600)
        assertEquals("Working", core.words().last())
        assertTrue(gets.isEmpty())
    }

    @Test fun switchingDoesNotReloadAJobPageDuringItsMinute() = runTest {
        val c = "thr_c"
        mac[c] = listOf(row(c, 1))
        val (phone, _) = paired()
        jobChat = b
        repeat(2) { n ->
            mac[b] = mac.getValue(b) + row(b, 4 + n)
            live.send(ev("chats", 910 + n, buildJsonObject { put("chats", list()) }))
            advanceTimeBy(1_000)
        }
        assertEquals(listOf(b), gets)
        phone.dispatch(Action.SelectThread(c))
        advanceTimeBy(1_000)
        assertFalse("recent=20" in lastPath, lastPath)
        advanceTimeBy(60_000)
        assertEquals(listOf(b, b), gets)
        assertEquals(mac[b], saved.cache[b])
    }

    @Test fun returningToAHalfAnswerKeepsTheWordsUntilHello() = returnWhileWriting(false)
    @Test fun returningOfflineKeepsTheHalfAnswer() = returnWhileWriting(true)

    private fun returnWhileWriting(offline: Boolean) = runTest {
        val (core, owner) = paired()
        val half = row(a, 2, "The first half of the answer").copy(complete = false, state = "streaming")
        mac[a] = mac.getValue(a) + half
        live.send(ev("message", 901, Json.encodeToJsonElement(Row.serializer(), half)))
        live.send(ev("chats", 902, buildJsonObject { put("chats", list()) }))
        advanceTimeBy(500)
        assertEquals(half.text, core.words().last())
        core.dispatch(Action.SelectThread(b))
        advanceTimeBy(5_000)
        assertFalse(a in saved.chats.loaded)
        if (offline) { owner.networkChanged(false); runCurrent() }
        openingMs = 1_000
        mac[a] = listOf(row(a, 1), row(a, 2, "The whole answer"))
        core.dispatch(Action.SelectThread(a))
        assertEquals(half.text, core.words().last())
        advanceTimeBy(900)
        assertEquals(half.text, core.words().last())
        advanceTimeBy(5_000)
        assertEquals(if (offline) half.text else "The whole answer", core.words().last())
    }

    @Test fun aPlaceOnThePhonesOwnLineDoesNotReadTheWholeChat() = runTest {
        mac[a] = (1..3000).map { row(a, it) }
        val (core, owner) = paired()
        core.dispatch(Action.RememberReading(ReadingAnchor("client-7", 12)))
        owner.backgrounded()
        advanceTimeBy(1_000)
        mac[a] = mac.getValue(a) + row(a, 3001)
        owner.foregrounded()
        advanceTimeBy(60_000)
        assertTrue(gets.isEmpty())
        core.dispatch(Action.LoadOlder)
        advanceTimeBy(120_000)
        assertEquals(listOf(a), gets)
        assertEquals(12, core.state.readingAnchor?.offset)
    }

    @Test fun jobLinesAreNotMissingRowsOfHistory() {
        val session = Session(selectedThreadId = a, olderAvailable = mapOf(a to true))
        for (line in listOf("okay:once", "answer:once", "question:job")) {
            assertFalse(session.copy(readingAnchor = ReadingAnchor(line, 40)).needsEarlierPage(a), line)
        }
        assertTrue(session.copy(readingAnchor = ReadingAnchor("$a-20", 40)).needsEarlierPage(a))
    }

    @Test fun theSecondPhotoBelongsToItsOriginalRow() = runTest {
        mac[a] = (1..3000).map { row(a, it) }
        val (core, owner) = paired()
        core.dispatch(Action.RememberReading(ReadingAnchor("$a-2990#1", 0)))
        owner.backgrounded(); advanceTimeBy(1000)
        mac[a] = mac.getValue(a) + row(a, 3001)
        owner.foregrounded(); advanceTimeBy(120_000)
        assertTrue(gets.isEmpty())
        assertTrue(core.state.messages.any { it.id == "$a-2990" })
    }

    @Test fun olderPagesReachTheReadingPlaceDuringADeltaStream() = runTest {
        mac[a] = (1..40).map { row(a, it) }
        val (core, owner) = paired()
        core.dispatch(Action.RememberReading(ReadingAnchor("$a-20", 0)))
        owner.backgrounded(); advanceTimeBy(1000)
        val partial = row(a, 201, "").copy(complete = false, state = "streaming")
        mac[a] = (1..200).map { row(a, it) } + partial
        owner.foregrounded(); advanceTimeBy(50)
        repeat(300) {
            live.send(ev("delta", 901, buildJsonObject {
                put("message_id", partial.id); put("thread_id", a); put("cursor", 901); put("text", "w$it ")
            }))
            advanceTimeBy(100)
        }
        assertEquals(listOf(a, a), gets)
        assertTrue(core.state.messages.any { it.id == "$a-20" })
        assertTrue(core.words().last().endsWith("w299 "))
    }

    private fun card(id: String, n: Int, kind: Int): Row {
        val item = row(id, n)
        if (kind == 2) {
            val q = QuestionCard(item.id, id, "Which month?", emptyList(), false, true,
                state = "open", revision = 1, delivered = true)
            return item.copy(kind = "question", text = q.text, question = q)
        }
        val file = RichFile(item.id, if (kind == 0) "Report.pdf" else "Chart.png", preview = kind == 1)
        return item.copy(kind = "file", text = file.name, file = file)
    }

    @Test fun finishedAttachmentDoesNotFinishTheTextBeforeIt() {
        val chat = ConversationThread(b, b, lastAt = at(2), state = "working")
        val base = Session(online = true, paired = true, selectedThreadId = a, capabilities = listOf("chats"),
            threads = listOf(ConversationThread(a, a), chat), chats = Chats(enabled = true, loaded = setOf(a)),
            cache = mapOf(a to emptyList(), b to listOf(row(b, 1))))
        val rows = listOf(row(b, 2, "The first result is").copy(complete = false, state = "streaming"), card(b, 3, 0))
        val done = ChatChanges(chats = listOf(base.threads.first(), chat.copy(state = "new")))
        val page = base.page(b, rows, false)
        assertEquals(listOf(rows.last()), page.cache[b])
        val current = page.updateChats(done, replace = true)
        assertEquals(setOf(b), current.duePages())
        assertTrue("recent=20" in ConnectionOwner.eventsPath(AppState.of(current, emptyList(), null, null), true))
        val live = base.copy(cache = base.cache + (b to rows), chats = base.chats.copy(loaded = setOf(a, b)))
        assertFalse(b in live.openThread(b).openThread(a).chats.loaded)
        assertFalse(b in live.updateChats(done, replace = true).chats.loaded)
    }

    @Test fun jobAtPairingKeepsFinishedRowsOfflineAndResumesWithoutRecent() = runTest {
        jobChat = b
        mac[b] = listOf(row(b, 1, "Update the website").copy(role = "ceo"), row(b, 2, "I started the job."))
        val (phone, owner) = paired()
        assertTrue("recent=" !in lastPath, lastPath)
        owner.networkChanged(false)
        runCurrent()
        assertEquals(mac[b], core().dispatch(Action.SelectThread(b)).messages)
        assertTrue(b in phone.state.chats.loaded)
    }

    @Test fun needsYouAndWorkingShareTheSameMinute() = runTest {
        paired()
        gets.clear()
        jobChat = b
        suspend fun change(n: Int, question: Boolean) {
            needsYou = question
            mac[b] = mac.getValue(b) + row(b, n)
            live.send(ev("chats", 900 + n, buildJsonObject { put("chats", list()) }))
            advanceTimeBy(1_000)
        }
        change(4, true)
        assertEquals(mac[b], saved.cache[b])
        change(5, false)
        change(6, true)
        advanceTimeBy(57_000)
        assertEquals(listOf(b), gets)
        advanceTimeBy(1_000)
        assertEquals(listOf(b, b), gets)
        assertEquals(mac[b], saved.cache[b])
        jobChat = null
        change(7, false)
        assertEquals(mac[b], saved.cache[b])
    }

    @Test fun jobKeepsFinishedWordsWhileTheTeamWorksAndWhenItStops() = runTest {
        mac[b] = listOf(row(b, 1, "Good morning."))
        val (phone, owner) = paired()
        gets.clear()
        jobChat = b
        suspend fun update() = live.send(ev("chats", 901, buildJsonObject { put("chats", list()) }))
        mac[b] = mac.getValue(b) + row(b, 2, "What does it cost? Then update the site.").copy(role = "ceo") +
            row(b, 3, "The price is $4,200. I started the job.")
        update()
        advanceTimeBy(1_000)
        assertEquals(mac[b], saved.cache[b])
        repeat(40) {
            mac[b] = mac.getValue(b) + row(b, it + 4)
            update()
            advanceTimeBy(1000)
        }
        advanceTimeBy(21_000)
        assertEquals(mac[b], saved.cache[b])
        assertEquals(listOf(b, b), gets)
        mac[b] = mac.getValue(b) + row(b, 44)
        update()
        advanceTimeBy(2_000)
        jobChat = null
        update()
        advanceTimeBy(1_000)
        assertEquals(listOf(b, b, b), gets)
        owner.networkChanged(false)
        runCurrent()
        assertEquals(mac[b], phone.dispatch(Action.SelectThread(b)).messages)
    }

    @Test fun jobWithPartialTextKeepsItsQuestionAndFinishedCard() {
        val rows = listOf(row(b, 1, "Update the website").copy(role = "ceo"), row(b, 2).copy(complete = false), card(b, 3, 0))
        val page = Session(selectedThreadId = a).page(b, rows, false)
        assertEquals(listOf(rows.first(), rows.last()), page.cache[b])
        assertFalse(b in page.chats.loaded)
    }

    @Test fun heldCallKeepsItsColonInStreamAndHistory() = runTest {
        val call = "call:planning"
        mac[call] = (1..101).map { row(call, it) }
        val (phone, _) = paired()
        phone.dispatch(Action.SelectThread(call))
        advanceTimeBy(1000)
        assertTrue("thread_id=$call" in lastPath, lastPath)
        phone.dispatch(Action.LoadOlder)
        assertEquals(call, gets.last())
        assertEquals(mac[call], phone.state.messages)
        val encoded = ConnectionOwner.eventsPath(phone.state.copy(selectedThreadId = "call:a&b?c=x"))
        assertTrue("thread_id=call:a%26b%3Fc%3Dx" in encoded, encoded)
    }

    @Test fun tenSwitchesOnlyTransferTheNewestRowsOnANewMac() = runTest {
        val text = "x".repeat(400)
        for (id in listOf(a, b)) mac[id] = (1..3000).map { row(id, it, text) }
        for (n in 3..20) mac["thr_$n"] = (1..40).map { row("thr_$n", it, text) }
        val (core, _) = paired()
        suspend fun switches(oldMac: Boolean): Long {
            fullHello = oldMac
            openings.clear()
            repeat(10) {
                val id = if (it % 2 == 0) b else a
                core.dispatch(Action.SelectThread(id))
                advanceTimeBy(1000)
                assertEquals(mac.getValue(id).takeLast(100), core.state.messages)
                assertTrue(core.state.olderAvailable)
                assertFalse("recent=" in lastPath)
            }
            assertEquals(10, openings.size)
            assertTrue(gets.isEmpty())
            return openings.sumOf { it.toLong() }
        }
        val full = switches(true)
        val limited = switches(false)
        println("Ten switches, 3000 rows, SSE bytes: full=$full limited=$limited")
        assertTrue(limited < full / 20)
        val resume = ConnectionOwner.eventsPath(core.state.copy(streamCursor = 412))
        assertTrue("hello_limit=100" in resume && "since=411" in resume, resume)
    }

    @Test fun newPageDoesNotJoinAnOlderIslandOfSavedRows() = runTest {
        mac[a] = (1..40).map { row(a, it) }
        val (core, owner) = paired()
        owner.backgrounded()
        advanceTimeBy(1000)
        mac[a] = (1..200).map { row(a, it) }
        openingMs = 500
        owner.foregrounded()
        advanceTimeBy(200)
        assertEquals((1..40).map { "m$it" }, core.words())
        advanceTimeBy(1000)
        assertEquals((101..200).map { "m$it" }, core.words())
        assertTrue(gets.isEmpty())
        core.dispatch(Action.LoadOlder)
        assertEquals((51..200).map { "m$it" }, core.words())
        core.dispatch(Action.LoadOlder)
        assertEquals(mac[a], core.state.messages)
        assertFalse(core.state.olderAvailable)
    }

    @Test fun newestHundredRowsFromARunningJobIncludeTheLiveAnswer() = runTest {
        jobChat = a
        val partial = row(a, 201, "First").copy(complete = false, state = "streaming")
        mac[a] = (1..200).map { row(a, it) } + partial
        val (core, _) = paired()
        assertTrue("hello_limit=100" in lastPath)
        assertEquals(mac.getValue(a).takeLast(100), core.state.messages)
        assertFalse(a in saved.chats.loaded)
        live.send(ev("delta", 901, buildJsonObject {
            put("message_id", partial.id); put("thread_id", a); put("cursor", 901); put("text", " part")
        }))
        runCurrent()
        assertEquals("First part", core.words().last())
        live.send(ev("message", 901, Json.encodeToJsonElement(Row.serializer(), row(a, 201, "First part"))))
        runCurrent()
        assertTrue(a in saved.chats.loaded)
        assertTrue(gets.isEmpty())
    }

    private suspend fun TestScope.hundredLiveRows(): RichCore {
        mac[a] = (1..150).map { row(a, it) }
        val (core, _) = paired()
        for (n in 151..260) {
            mac[a] = mac.getValue(a) + row(a, n)
            live.send(ev("message", 5000 + n, Json.encodeToJsonElement(Row.serializer(), row(a, n).copy(cursor = 5000L + n))))
        }
        runCurrent()
        return core
    }

    @Test fun scrollAtTheLiveEdgeWaitsForTheOpeningPage() = runTest {
        val core = hundredLiveRows()
        core.dispatch(Action.SelectThread(b))
        advanceTimeBy(100)
        openingMs = 800
        core.dispatch(Action.SelectThread(a))
        runCurrent()
        core.dispatch(Action.RememberReading(ReadingAnchor("$a-165", 0)))
        core.dispatch(Action.LoadOlder)
        advanceTimeBy(300)
        assertTrue(gets.isEmpty())
        advanceTimeBy(2000)
        assertEquals(listOf(a), gets)
        assertEquals((111..260).map { "m$it" }, core.words())
    }

    @Test fun scrollBackAfterMoreThanAHundredLiveRows() = runTest {
        val core = hundredLiveRows()
        core.dispatch(Action.LoadOlder)
        assertEquals((1..260).map { "m$it" }, core.words())
        assertFalse(core.state.olderAvailable)
    }

    @Test fun chatsConvergeAfterShortWalks() = runTest {
        val initial = Fixtures.fixture("offline").session
        val ids = listOf(a, b, "call:planning") + (4..20).map { "thr_$it" }
        val cache = ids.associateWith { id -> (1..4).map { row(id, it) } }
        val entries = ids.map { ConversationThread(it, it, lastAt = at(4), state = "new") }
        val base = initial.copy(threads = entries, selectedThreadId = a, cache = cache, olderAvailable = emptyMap(),
            capabilities = listOf("chats"), chats = Chats(enabled = true, loaded = ids.toSet()), streamCursor = 900)
        repeat(3072) { seed ->
            try { walk(seed, base, ids) }
            catch (failure: Throwable) { throw AssertionError("seed=$seed reads=$gets", failure) }
        }
    }

    private suspend fun TestScope.walk(seed: Int, base: Session, ids: List<String>) {
        val random = kotlin.random.Random(seed)
        jobChat = null
        mac.clear(); mac.putAll(base.cache)
        gets.clear()
        failOnce = random.nextBoolean()
        failed = null
        val target = ids.random(random)
        val other = ids.filterNot { it == target }.random(random)
        val anchor = ReadingAnchor("$target-2", random.nextInt(40))
        saved = base
        var phone = core()
        legacyPages = seed % 2 == 0
        requestMs = listOf(100L, 200L, 300L)[seed % 3]
        val cadence = if (seed % 4 < 2) 100L else 250L
        var service: Job? = null
        var deliver: (suspend (ByteArray) -> Unit)? = null
        var connected: String? = null
        val budget = mutableMapOf<String, Int>()
        fun allowRead(id: String) { budget[id] = budget.getOrDefault(id, 0) + 1 }
        var hub = 900
        suspend fun select(id: String) {
            if (phone.state.selectedThreadId == id) return
            allowRead(id)
            phone.dispatch(Action.SelectThread(id))
            runCurrent()
        }
        suspend fun close() {
            service?.cancelAndJoin()
            phone.backgrounded()
            phone = core()
        }
        fun checkOpen() {
            val id = connected ?: return
            assertEquals(id, phone.state.selectedThreadId, "seed=$seed")
            assertEquals(mac.getValue(id).map { it.id to it.text }, phone.state.messages.map { it.id to it.text }, "seed=$seed chat=$id")
        }
        suspend fun emit(name: String, data: JsonElement) {
            deliver?.invoke(ev(name, hub, data).toByteArray())
            checkOpen()
        }
        suspend fun message(r: Row, cursor: Int = hub) = emit("message", Json.encodeToJsonElement(Row.serializer(), r.copy(cursor = cursor.toLong())))
        suspend fun directory() = emit("chats", buildJsonObject { put("chats", list()) })
        suspend fun connect(tail: List<Row>) {
            val requested = phone.state.selectedThreadId!!
            val replay = random.nextBoolean()
            val stream = EventStream { request, onOpen, onBytes ->
                val path = request.url.substringBefore("&auth=")
                // The events route takes the raw query value, even for call:<id>.
                val id = path.substringAfter("thread_id=").substringBefore('&')
                assertTrue(id in mac, path)
                delay(1500)
                assertNull(deliver)
                onOpen(200)
                deliver = onBytes
                try {
                    if ("since=" in path && replay) {
                        for (row in tail) { hub++; message(row) }
                        directory()
                    } else {
                        onBytes(hello(id, path).toByteArray())
                        if ("recent=20" in path) for ((t, rows) in mac) if (t != id) {
                            onBytes(("event: recent\ndata: " + buildJsonObject {
                                put("thread_id", t); put("messages", json(rows)); put("more", false)
                            } + "\n\n").toByteArray())
                        }
                    }
                    connected = id
                    checkOpen()
                    awaitCancellation()
                } finally {
                    connected = null
                    deliver = null
                }
            }
            val owner = ConnectionOwner(phone, MacApi(http, keys), stream)
            service = launch { owner.run() }
            advanceTimeBy(700)
            if (random.nextBoolean()) select(if (requested == target) other else target)
            advanceTimeBy(1501)
            assertNotNull(connected)
        }
        select(target)
        phone.dispatch(Action.Compose("draft $seed"))
        phone.dispatch(Action.RememberReading(anchor))
        if (random.nextBoolean()) select(other)
        close()
        val missed = (5..random.nextInt(5, 9)).map { row(target, it) }
        mac[target] = mac.getValue(target) + missed
        missed.forEach { allowRead(target) }
        connect(missed)
        repeat(random.nextInt(1, 4)) {
            advanceTimeBy(random.nextLong(600))
            val id = if (random.nextBoolean()) target else other
            val mixed = (seed + it) % 4
            if (mixed != 3) {
                // A tool call closes the first run of text before the next one opens.
                val earlier = row(id, mac.getValue(id).size + 1, "I’ll check the report.")
                hub++
                mac[id] = mac.getValue(id) + earlier
                message(earlier)
            }
            val held = mac.getValue(id)
            val n = held.size + 1
            val start = row(id, n, "").copy(complete = false, state = "streaming")
            hub++
            mac[id] = held + start
            message(start)
            directory()
            allowRead(id) // Once while working, in addition to the read when it ends.
            val cards = if (mixed == 3) emptyList() else listOf(card(id, n + 1, mixed))
            val textCursor = hub
            for (item in cards) {
                hub++
                mac[id] = mac.getValue(id) + item
                message(item)
            }
            var text = ""
            repeat(random.nextInt(2, 9)) { i ->
                val word = "word$i "
                text += word
                mac[id] = held + start.copy(text = text) + cards
                emit("delta", buildJsonObject {
                    put("message_id", start.id); put("thread_id", id); put("cursor", textCursor); put("text", word)
                })
                if (random.nextInt(4) == 0) {
                    select(if (random.nextBoolean()) target else other)
                    if (random.nextBoolean()) advanceTimeBy(1501)
                }
                advanceTimeBy(cadence)
                checkOpen()
            }
            val reply = row(id, n, text)
            val reconnect = random.nextInt(5)
            if (reconnect == 0) {
                close()
                connect(listOf(start.copy(text = text)) + cards)
                advanceTimeBy(random.nextLong(500))
            }
            if (reconnect == 1) close()
            mac[id] = held + reply + cards
            if (reconnect == 1) connect(listOf(reply) + cards) else {
                if (reconnect != 2 || phone.state.selectedThreadId == id) message(reply, textCursor)
                advanceTimeBy(random.nextLong(500))
                directory()
            }
            allowRead(id)
        }
        if (seed % 5 == 0) {
            // The team keeps working after Rich finishes, including while the phone leaves.
            advanceTimeBy(2000)
            val id = if (phone.state.selectedThreadId == target) other else target
            jobChat = id
            repeat(3) {
                val next = row(id, mac.getValue(id).size + 1, "Job update $it")
                mac[id] = mac.getValue(id) + next
                hub++
                if (random.nextBoolean()) message(next)
                directory()
                advanceTimeBy(random.nextLong(500, 5000))
            }
            allowRead(id) // First update.
            allowRead(id) // The other two updates share the next minute.
            advanceTimeBy(61_000)
            checkOpen()
            close()
            assertEquals(mac[id], phone.dispatch(Action.SelectThread(id)).messages)
            phone.dispatch(Action.SelectThread(if (id == target) other else target))
            connect(emptyList())
        }
        advanceTimeBy(65_000); runCurrent() // Allow the last 1.5 s reconnect and one Needs you minute.
        checkOpen()
        service!!.cancelAndJoin()
        assertTrue(saved.online)
        for ((id, rows) in mac) {
            val actual = saved.cache.getValue(id)
            assertEquals(rows, actual.mapIndexed { index, r -> r.copy(cursor = index + 1L) }, id)
            assertTrue(id in saved.chats.loaded, id)
        }
        assertEquals(anchor, saved.anchor(target))
        assertEquals("draft $seed", if (target == saved.selectedThreadId) saved.draft else saved.chats.drafts[target]?.text)
        // The transport can retry the one dropped attempt. Count all other requests by chat.
        for ((id, count) in gets.groupingBy { it }.eachCount()) {
            val reads = if (id == failed) count - 1 else count
            assertTrue(reads <= budget.getOrDefault(id, 0), "chat=$id budget=$budget dropped=$failed")
        }
    }
}
