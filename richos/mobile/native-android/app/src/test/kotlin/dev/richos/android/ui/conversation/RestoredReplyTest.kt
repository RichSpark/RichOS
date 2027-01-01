package dev.richos.android.ui.conversation

import android.app.Application
import androidx.compose.runtime.BroadcastFrameClock
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.test.core.app.ApplicationProvider
import dev.richos.android.app.LocalSessionStore
import dev.richos.android.core.Action
import dev.richos.android.core.AppState
import dev.richos.android.core.Clock
import dev.richos.android.core.ConnectionOwner
import dev.richos.android.core.EventStream
import dev.richos.android.core.LinkStatus
import dev.richos.android.core.OutboxItem
import dev.richos.android.core.OutboxStorage
import dev.richos.android.core.Ports
import dev.richos.android.core.Receipt
import dev.richos.android.core.ReadingAnchor
import dev.richos.android.core.dev.DevKeys
import dev.richos.android.core.protocol.HttpResponse
import dev.richos.android.core.RichCore
import dev.richos.android.core.Transport
import dev.richos.android.core.dev.Fixtures
import dev.richos.android.core.protocol.DeviceKeys
import dev.richos.android.core.protocol.Http
import dev.richos.android.core.protocol.MacApi
import dev.richos.android.core.protocol.Row
import dev.richos.android.ui.RichApp
import dev.richos.android.ui.UiEvent
import dev.richos.android.ui.model.TimeLabels
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.io.IOException
import java.util.UUID

/**
 * D02, what a cold launch shows: the conversation the real core restores from the real
 * [LocalSessionStore], drawn by the real app, measured on the Compose clock one frame at a time
 * (the [dev.richos.android.ui.IdleFramesTest] method: a frame is busy when an animation waited on
 * it or the recomposer applied a change during it).
 *
 * A reply still arriving when the app last saved has no stream behind it after a cold launch. It
 * shows the words that arrived, marked unfinished with an ellipsis, with no time and no motion: the
 * blinking caret and the thinking dots mean "arriving now", and only an open stream makes that
 * true. The Honor measured the untruthful version at 61 frames in 30 s, every gap 499.1 ms.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], application = Application::class, qualifiers = "w360dp-h640dp-xhdpi")
class RestoredReplyTest {
    @get:Rule
    val compose = createComposeRule()

    private val dir = File(ApplicationProvider.getApplicationContext<Application>().cacheDir, UUID.randomUUID().toString()).apply { mkdirs() }
    private var clock: BroadcastFrameClock? = null
    private var current by mutableStateOf<AppState?>(null)

    @After
    fun clean() { dir.deleteRecursively() }

    private val mineAt = "2026-09-24T18:29:00.000Z"
    private val replyAt = "2026-09-24T18:31:00.000Z"
    private val partial = "ack: Draft kept across"

    private fun ports() = Ports(
        storage = object : OutboxStorage {
            override suspend fun all(): List<OutboxItem> = emptyList()
            override suspend fun put(item: OutboxItem) = Unit
            override suspend fun remove(clientId: String) = Unit
        },
        session = LocalSessionStore(dir, Clock { 0 }),
        transport = object : Transport {
            override suspend fun sendText(item: OutboxItem): Receipt = throw IOException("nothing is sent in this test")
        },
        clock = { 0 },
        ids = { "d02" },
        http = Http { request ->
            val before = request.url.substringAfter("before=").substringBefore('&').toInt()
            requests += before
            delay(requestMs)
            HttpResponse(200, mapOf("x-richos-challenge" to "next"), page(minOf(before - 1, latest), 50).toByteArray())
        },
        keys = object : DeviceKeys {
            override suspend fun publicPoint(origin: String): ByteArray = DevKeys.point
            override suspend fun sign(origin: String, data: ByteArray): ByteArray = DevKeys.sign(data)
            override suspend fun delete(origin: String) = Unit
        },
    )

    private val requests = mutableListOf<Int>()
    private var requestMs = 0L
    private var latest = 0
    private fun row(n: Int, cursor: Int = n) =
        """{"id":"r$n","thread_id":"general","cursor":$cursor,"role":"rich","text":"message $n","created_at":"$replyAt"}"""

    private fun page(end: Int, limit: Int): String {
        val rows = (maxOf(1, end - limit + 1)..end).joinToString { row(it) }
        return """{"messages":[$rows],"more":${end > limit}}"""
    }

    private suspend fun hello(core: RichCore, end: Int) {
        latest = end
        val chats = """[{"id":"general","title":"General"},{"id":"other","title":"Other"}]"""
        val data = """{"thread_id":"general","chats":$chats,"capabilities":["chats"],${page(end, 100).drop(1)}"""
        core.dispatch(Action.Receive("event: hello\ndata: $data\n\n"))
        core.dispatch(Action.Network(true))
    }

    private suspend fun liveWindow(start: Int, end: Int): RichCore {
        LocalSessionStore(dir).write(Fixtures.fixture("offline").session)
        val core = RichCore.open(ports())
        hello(core, start)
        latest = end
        core.dispatch(Action.Receive((start + 1..end).joinToString("") {
            "id: ${5000 + it}\nevent: message\ndata: ${row(it, 5000 + it)}\n\n"
        }))
        return core
    }

    @Test fun historyAfterRestartAtALiveMessage() = runBlocking {
        val old = liveWindow(10, 115)
        old.dispatch(Action.RememberReading(ReadingAnchor("r60", 0)))
        val core = RichCore.open(ports())
        assertEquals(5016L, core.state.messages.first().cursor)
        show(core.state)
        assertEquals(1, shown("message 60"))
        hello(core, 117)
        show(core.dispatch(Action.LoadOlder))
        assertEquals((1..117).map { "r$it" }, core.state.messages.map { it.id })
        assertEquals(listOf(18), requests)
        assertEquals(1, shown("message 60"))
    }

    @Test fun historyOnReturningBeforeTheOpeningPage() = runBlocking {
        val core = liveWindow(150, 260)
        core.dispatch(Action.SelectThread("other"))
        core.dispatch(Action.SelectThread("general"))
        assertEquals(5161L, core.state.messages.first().cursor)
        core.dispatch(Action.RememberReading(ReadingAnchor("r165", 0)))
        show(core.dispatch(Action.LoadOlder))
        hello(core, 260)
        show(core.state)
        assertEquals((161..260).map { "r$it" }, core.state.messages.map { it.id })
        assertEquals(emptyList<Int>(), requests)
        show(core.dispatch(Action.LoadOlder))
        assertEquals(listOf(161), requests)
        assertEquals((111..260).map { "r$it" }, core.state.messages.map { it.id })
        assertEquals(1, shown("message 165"))
    }

    @Test fun readingBackFromTheLastPageRowBeforeLiveMessages() = runBlocking {
        val first = liveWindow(150, 249)
        first.dispatch(Action.LoadOlder)
        requests.clear()
        val core = RichCore.open(ports())
        assertEquals("r150", core.state.messages.first().id)
        core.dispatch(Action.Network(true))
        core.dispatch(Action.LoadOlder)
        assertEquals(listOf(150), requests)
        assertEquals((100..249).map { "r$it" }, core.state.messages.map { it.id })
    }

    private fun omitPageCounts() {
        val file = File(dir, "history.json")
        val saved = Json.parseToJsonElement(file.readText()).jsonObject
        file.writeText(JsonObject(saved - "pagedRows").toString())
    }

    // 1.0.1 stored the stream position separately from the rows, even after trimming.
    private suspend fun releasedHistory(reading: Boolean, live: Boolean = false) {
        val rows = (101..300).map {
            Row("r$it", "general", if (live) 5000L + it else it.toLong(), "rich", text = "message $it", createdAt = replyAt)
        }
        LocalSessionStore(dir).write(Fixtures.fixture("offline").session.copy(
            draft = "Keep this draft", olderAvailable = mapOf("general" to true),
            cache = mapOf("general" to if (reading) rows else rows.takeLast(100)),
            readingAnchor = if (reading) ReadingAnchor("r150", 0) else null, streamCursor = 5301L))
        omitPageCounts()
    }

    @Test fun upgradeAfterAChatListChangeNeedsAPageOnlyOnce() = runBlocking {
        LocalSessionStore(dir).write(Fixtures.fixture("offline").session)
        val first = RichCore.open(ports())
        hello(first, 300)
        first.dispatch(Action.Receive("event: recent\ndata: {\"thread_id\":\"other\",\"messages\":[],\"more\":false}\n\n"))
        first.dispatch(Action.Receive("id: 5301\nevent: chats\ndata: {\"chats\":[{\"id\":\"other\",\"title\":\"Other!\"}]}\n\n"))
        first.dispatch(Action.Network(false))
        assertTrue("since=5300" in ConnectionOwner.eventsPath(RichCore.open(ports()).state))
        omitPageCounts()
        checkFirstScroll()
    }

    @Test fun upgradeFromReleaseCanScrollAtOnce() = runBlocking {
        releasedHistory(reading = false)
        checkFirstScroll()
    }

    private suspend fun checkFirstScroll() {
        val core = RichCore.open(ports())
        latest = 300
        val path = ConnectionOwner.eventsPath(core.state)
        assertEquals("r201", core.state.messages.first().id)
        if ("since=" !in path) hello(core, 300) else core.dispatch(Action.Network(true))
        core.dispatch(Action.LoadOlder)
        assertEquals(path, listOf(201), requests)
        assertTrue(path, "since=" !in path)
        assertEquals("r151", core.state.messages.first().id)
    }

    @Test fun upgradeFromReleaseKeepsReadingPlace() = runTest {
        releasedHistory(reading = true)
        checkRestart(300, 150)
        assertEquals("Keep this draft", LocalSessionStore(dir).read().draft)
    }

    @Test fun upgradeFromReleaseDoesNotTrustConsecutiveLiveIds() = runBlocking {
        releasedHistory(reading = true, live = true)
        val core = RichCore.open(ports())
        core.dispatch(Action.Network(true))
        core.dispatch(Action.LoadOlder)
        assertTrue(requests.isEmpty())
        hello(core, 300)
        core.dispatch(Action.LoadOlder)
        assertEquals(listOf(201), requests)
        assertEquals("r151", core.state.messages.first().id)
    }

    @Test fun upgradeWithPagedHistoryKeepsReadingPlace() = restartReading(300, 2, 150, upgrade = true)

    @Test fun readingBackAfterRestart() = restartReading(300, 2, 150)

    @Test fun readingBackManyPagesAfterRestart() = restartReading(1000, 14, 340)

    private fun restartReading(total: Int, loads: Int, at: Int, upgrade: Boolean = false) = runTest {
        LocalSessionStore(dir).write(Fixtures.fixture("offline").session)
        val first = RichCore.open(ports())
        hello(first, total)
        repeat(loads) { first.dispatch(Action.LoadOlder) }
        assertEquals(loads, requests.size)
        first.dispatch(Action.RememberReading(ReadingAnchor("r$at", 0)))
        first.dispatch(Action.Network(false))
        if (upgrade) omitPageCounts()
        requests.clear()
        checkRestart(total, at)
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private suspend fun TestScope.checkRestart(total: Int, at: Int) {
        latest = total
        requestMs = 150L

        val ports = ports()
        val core = RichCore.open(ports)
        assertEquals("r${at - 20}", core.state.messages.first().id)
        fun position() = compose.onAllNodesWithText("message $at").fetchSemanticsNodes().single().boundsInRoot.top
        show(core.state)
        val top = position()
        var missing = false
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            core.states.collect { state -> if (state.messages.none { it.id == "r$at" }) missing = true }
        }
        // Keep the same reply controls across reconnect (1.0.1's Mac offered audio).
        val capabilities = Json.encodeToString((core.state.capabilities + "chats").distinct())
        val stream = EventStream { _, opened, bytes ->
            opened(200)
            val data = """{"challenge":"next","thread_id":"general","chats":[{"id":"general","title":"General"}],"capabilities":$capabilities,${page(total, 100).drop(1)}"""
            bytes("event: hello\ndata: $data\n\n".toByteArray())
            delay(15_000) // The Mac keeps a quiet stream open.
            bytes(": keepalive\n\n".toByteArray())
            awaitCancellation()
        }
        val owner = ConnectionOwner(core, MacApi(ports.http, ports.keys), stream)
        backgroundScope.launch { owner.run() }
        repeat(1200) { delay(25) }
        assertTrue("Connection after restart: ${core.state.connection}", core.state.online)
        assertTrue("reading row $at disappeared, history reads: $requests", !missing)
        assertEquals(emptyList<Int>(), requests)
        show(core.state)
        val after = position()
        println("Message $at of $total at $top px on restart and $after px after hello, history reads: ${requests.size}")
        assertTrue(top > 0)
        assertEquals(top, after)
        // The restored window is usable for the next scroll, too.
        core.dispatch(Action.LoadOlder)
        assertEquals(listOf(at - 20), requests)
        assertEquals("r${at - 70}", core.state.messages.first().id)
    }

    /** What the last process saved, then a new process: the reply as it was mid-stream. */
    private fun coldLaunchWith(replyText: String): RichCore = runBlocking {
        val saved = Fixtures.fixture("online").session.copy(
            online = true,
            cache = mapOf("general" to listOf(
                Row("turn_7:user", "general", 6, "ceo", text = "Draft kept across Home", createdAt = mineAt),
                Row("turn_7:text:0", "general", 7, "rich", text = replyText, createdAt = replyAt, state = "streaming", complete = false),
            )),
        )
        LocalSessionStore(dir, Clock { 0 }).write(saved)
        RichCore.open(ports())
    }

    private fun show(state: AppState) {
        if (current == null) {
            compose.mainClock.autoAdvance = false
            current = state
            compose.setContent {
                LaunchedEffect(Unit) { clock = coroutineContext[MonotonicFrameClock] as BroadcastFrameClock }
                current?.let { RichApp(it, onEvent = { _: UiEvent -> }) }
            }
        } else {
            current = state
            Snapshot.sendApplyNotifications()
        }
        compose.mainClock.advanceTimeBy(3_000)
    }

    private fun changes() = Recomposer.runningRecomposers.value.sumOf { it.changeCount }

    /** Busy frames among the next [frames] (60 a second). */
    private fun busyFrames(frames: Int = 120): Int {
        var busy = 0
        repeat(frames) {
            val before = changes()
            val waiting = clock!!.hasAwaiters
            compose.mainClock.advanceTimeByFrame()
            if (waiting || changes() != before) busy++
        }
        return busy
    }

    private fun shown(text: String) = compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().size

    private val replyTime get() = TimeLabels.row(replyAt, null)
    private val mineTime get() = TimeLabels.row(mineAt, null)

    @Test
    fun `a reply cut off by process death shows its words, unfinished and still, while the Mac is away`() {
        val core = coldLaunchWith(partial)
        assertTrue("restored offline: no stream is behind the reply", !core.state.online)
        show(core.state)
        assertEquals("the words that arrived, marked unfinished", 1, shown("$partial…"))
        assertEquals("the caret that means 'arriving now' is not drawn", 0, shown("$partial …"))
        assertEquals("an unfinished reply carries no time", 0,
            compose.onAllNodesWithContentDescription(replyTime, substring = true).fetchSemanticsNodes().size)
        assertEquals("your own message keeps its time", 1,
            compose.onAllNodesWithContentDescription(mineTime, substring = true).fetchSemanticsNodes().size)
        assertEquals("busy frames in 2 s at rest", 0, busyFrames())
        compose.mainClock.advanceTimeBy(30_000)
        assertEquals("busy frames in 2 s, half a minute later", 0, busyFrames())
    }

    /**
     * A reply that had begun with no words yet: not the thinking dots, which say Rich is replying
     * now, but the same still ellipsis, where the reply will stand once the stream is back. The row
     * stays in place, so nothing jumps when the Mac's rows replace it.
     */
    @Test
    fun `a reply with no words yet leaves no thinking dots behind a closed stream`() {
        val core = coldLaunchWith("")
        show(core.state)
        assertEquals("no 'Rich is replying' without a stream", 0,
            compose.onAllNodesWithContentDescription("Rich is replying").fetchSemanticsNodes().size)
        assertEquals("the unfinished reply stands as an ellipsis", 1, compose.onAllNodesWithText("…").fetchSemanticsNodes().size)
        assertEquals("busy frames in 2 s at rest", 0, busyFrames())
    }

    /** The positive probe: the same reply with the stream open IS arriving, and the caret moves. */
    @Test
    fun `once the stream is open the reply is arriving again, with its caret`() {
        val core = coldLaunchWith(partial)
        show(core.state)
        assertEquals(0, busyFrames())
        val live = runBlocking { core.dispatch(Action.Link(LinkStatus.OPEN)) }
        show(live)
        assertEquals("the caret is drawn", 1, shown("$partial …"))
        assertEquals("the caret blinks every frame it is on screen", 120, busyFrames())
        // The link drops again: the reply is still, and says it is unfinished.
        show(runBlocking { core.dispatch(Action.Link(LinkStatus.AWAY)) })
        assertEquals(1, shown("$partial…"))
        compose.mainClock.advanceTimeBy(15_000)
        assertEquals("busy frames once the Reconnecting notice has rested", 0, busyFrames())
    }
}
