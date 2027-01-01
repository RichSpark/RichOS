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
    private val gets = mutableListOf<String>()
    private var openingMs = 0L
    private var saved = Session()
    private val live = kotlinx.coroutines.channels.Channel<String>(kotlinx.coroutines.channels.Channel.UNLIMITED)

    private fun json(rows: List<Row>) = Json.encodeToJsonElement(kotlinx.serialization.builtins.ListSerializer(Row.serializer()), rows)
    private fun list() = buildJsonArray { for ((id, rows) in mac) add(buildJsonObject {
        put("id", id); put("title", id); put("company_id", "north"); put("last_at", rows.last().createdAt); put("last_words", rows.last().text) }) }
    private fun hello(t: String) = "id: 900\nevent: hello\ndata: " + buildJsonObject {
        put("challenge", "c"); put("thread_id", t); put("capabilities", JsonArray(listOf("text", "chats").map(::JsonPrimitive)))
        put("companies", buildJsonArray { add(buildJsonObject { put("id", "north"); put("name", "North") }) })
        put("chats", list()); put("messages", json(mac.getValue(t))) } + "\n\n"

    private val http = object : Http {
        override suspend fun send(request: HttpRequest): HttpResponse {
            val q = request.url.substringAfter('?', "").split('&').associate { it.substringBefore('=') to it.substringAfter('=', "") }
            val t = q["thread_id"]; val before = q["before"]?.toLongOrNull()
            if (t == null || before == null) return HttpResponse(404, mapOf("x-richos-challenge" to "c"), ByteArray(0))
            gets += t; delay(100)
            val older = mac.getValue(t).filter { it.cursor < before }; val page = older.takeLast(50)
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
        delay(openingMs)
        onOpen(200)
        onBytes(hello(t).toByteArray())
        if ("recent=20" in path) for ((id, rows) in mac) if (id != t) onBytes(("event: recent\ndata: " + buildJsonObject {
            put("thread_id", id); put("messages", json(rows.takeLast(30))); put("more", rows.size > 30) } + "\n\n").toByteArray())
        for (frame in live) onBytes(frame.toByteArray())
    }
    private suspend fun core() = RichCore.open(Ports(
        storage = object : OutboxStorage {
            override suspend fun all() = emptyList<OutboxItem>()
            override suspend fun put(item: OutboxItem) = Unit
            override suspend fun remove(clientId: String) = Unit
        },
        session = object : SessionStore {
            override suspend fun read() = saved
            override suspend fun write(session: Session) { saved = session }
        },
        transport = null, clock = Clock { Fixtures.EPOCH }, ids = IdSource { "x" }, http = http, keys = keys))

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

    /** Open the app, tap B while the line is still opening. */
    @Test fun tappingAnotherChatBeforeTheHello() = runTest {
        val (core, owner) = paired()
        owner.backgrounded(); advanceTimeBy(1_000)
        mac[b] = (1..5).map { row(b, it) }          // Rich wrote m4 and m5 in B meanwhile
        openingMs = 1_500; gets.clear()
        owner.foregrounded(); advanceTimeBy(700); runCurrent()
        core.dispatch(Action.SelectThread(b))        // 0.7 s after the app came up
        advanceTimeBy(60_000); runCurrent()
        assertEquals(listOf(b), gets)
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
}
