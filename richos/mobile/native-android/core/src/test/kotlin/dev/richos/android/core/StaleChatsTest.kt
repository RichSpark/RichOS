package dev.richos.android.core

import dev.richos.android.core.dev.*
import dev.richos.android.core.protocol.Row
import java.io.File
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.*
import kotlinx.serialization.json.*
import kotlin.test.*

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class StaleChatsTest {
    private val vectors = Json.parseToJsonElement(File(System.getProperty("richos.conformance"), "chats-and-jobs.json").readText()).jsonObject
    private val chat = "thr_catalog"
    private fun at(n: Int) = isoMillis(Fixtures.EPOCH + n * 1000L)
    private fun row(thread: String, n: Int, cursor: Int = n, text: String = "m$n", complete: Boolean = true) = buildJsonObject {
        put("id", "$thread-$n"); put("thread_id", thread); put("cursor", cursor); put("role", "rich"); put("kind", "text"); put("text", text)
        put("created_at", at(n)); put("state", if (complete) "complete" else "streaming"); put("complete", complete)
    }
    private fun chats(last: Int) = JsonArray(vectors.getValue("hello").jsonObject.getValue("chats").jsonArray.map {
        if (it.jsonObject.getValue("id").jsonPrimitive.content != chat) it
        else JsonObject(it.jsonObject + mapOf("last_at" to JsonPrimitive(at(last)), "last_words" to JsonPrimitive("m$last")))
    })
    private fun hello(last: Int) = JsonObject(vectors.getValue("hello").jsonObject + mapOf(
        "capabilities" to JsonArray(listOf("text", "chats").map(::JsonPrimitive)), "thread_id" to JsonPrimitive("thr_lease"),
        "chats" to chats(last), "messages" to JsonArray(listOf(row("thr_lease", 1)))))
    private suspend fun RichCore.frame(name: String, body: JsonElement) = dispatch(Action.Receive("event: $name\ndata: $body\n\n"))
    private fun recent(thread: String, last: Int) = buildJsonObject {
        put("thread_id", thread); put("messages", JsonArray((maxOf(1, last - 29)..last).map { row(thread, it) })); put("more", last > 30) }

    private suspend fun phone(macRows: List<JsonObject>): DevRuntime {
        val doc = Fixtures.fixture("offline")
        return DevRuntime.create(doc.copy(mac = doc.mac.copy(history = mapOf(chat to macRows.map { Json.decodeFromJsonElement<Row>(it) }))))
    }
    private enum class Route(val saved: Int, val last: Int) {
        AWAY(3, 5), LIVE_BEFORE_OPEN(3, 6), CUT_OFF(4, 4), BUSY(30, 80),
        OVERLAP(10, 70), NOT_SAVED(0, 40), DROPPED(0, 5), THEN_OFFLINE(3, 6),
    }

    @Test fun pairingNamesOnlyTheOpenChatBeforeHello() {
        val session = Fixtures.fixture("offline").session
        val first = session.copy(threads = session.threads.take(1), capabilities = listOf("chats"), chats = Chats(enabled = true))
        assertTrue("recent=20" in ConnectionOwner.eventsPath(AppState.of(first, emptyList(), null, null)))
    }

    @Test fun away() = route(Route.AWAY)
    @Test fun liveBeforeOpen() = route(Route.LIVE_BEFORE_OPEN)
    @Test fun cutOff() = route(Route.CUT_OFF)
    @Test fun busy() = route(Route.BUSY)
    @Test fun overlap() = route(Route.OVERLAP)
    @Test fun notSaved() = route(Route.NOT_SAVED)
    @Test fun dropped() = route(Route.DROPPED)
    @Test fun offlineAfterRefresh() = route(Route.THEN_OFFLINE)

    @Test fun leaveDuringAnAnswerAndReceiveItsEndAtTheSameListTime() = runTest {
        val dev = phone((1..4).map { row(chat, it) })
        val core = dev.core
        core.frame("hello", hello(4))
        core.frame("recent", recent("thr_invoice", 2))
        core.dispatch(Action.Network(true))
        val pages = launch { core.refreshChats() }
        runCurrent()
        core.dispatch(Action.SelectThread(chat))
        val partial = (1..3).map { row(chat, it) } + row(chat, 4, text = "m", complete = false)
        core.frame("hello", JsonObject(hello(4) + mapOf("thread_id" to JsonPrimitive(chat), "messages" to JsonArray(partial))))
        assertEquals("m", core.state.messages.last().text)
        core.dispatch(Action.SelectThread("thr_lease"))
        core.frame("hello", hello(4))
        core.frame("recent", buildJsonObject {
            put("thread_id", chat); put("messages", JsonArray(partial.takeLast(1))); put("more", true)
        })
        assertEquals(listOf("m1", "m2", "m3", "m"), dev.export().session.cache.getValue(chat).map { it.text })
        core.frame("message", row(chat, 4))
        advanceUntilIdle()
        pages.cancel()
        core.dispatch(Action.Network(false))
        assertEquals("m4", core.dispatch(Action.SelectThread(chat)).messages.last().text)
        assertEquals(1, dev.export().mac.eventReads)
    }

    private fun route(route: Route) = runTest {
        val (saved, last) = route.saved to route.last
        val dev = phone((1..last).map { row(chat, it) })
        var core = dev.core
        core.frame("hello", hello(saved))
        core.dispatch(Action.SelectThread("thr_lease"))
        core.frame("recent", recent("thr_invoice", 2))
        if (saved > 0 && route != Route.CUT_OFF) core.frame("recent", recent(chat, saved))
        if (route == Route.CUT_OFF || route == Route.OVERLAP) {
            core.dispatch(Action.SelectThread(chat))
            if (route == Route.CUT_OFF) {
                core.frame("recent", recent(chat, 3))
                core.frame("message", row(chat, 4, text = "m", complete = false))
            } else for (n in 11..30) core.frame("message", row(chat, n, cursor = 500 + n))
            core.dispatch(Action.SelectThread("thr_lease"))
        }
        core.dispatch(Action.Network(false))
        dev.execute(DevRequest.Restart)
        core = dev.core
        val task = launch { core.refreshChats() }
        runCurrent()
        val live = route in listOf(Route.LIVE_BEFORE_OPEN, Route.THEN_OFFLINE, Route.NOT_SAVED)
        core.frame("hello", hello(if (live) last - 1 else last))
        core.dispatch(Action.Network(true))
        if (route == Route.BUSY) core.frame("recent", recent(chat, last))
        if (live) {
            core.frame("message", row(chat, last))
            core.frame("chats", buildJsonObject { put("chats", chats(last)) })
            assertEquals(saved, dev.export().session.cache[chat].orEmpty().size, "live rows must wait for the whole page")
        }
        if (route == Route.DROPPED) dev.execute(DevRequest.SetTransport(TransportMode.UNREACHABLE))
        if (route == Route.THEN_OFFLINE) {
            advanceUntilIdle()
            core.dispatch(Action.Network(false))
        }
        // This table tests the closed chat cache. The open chat gets its own
        // hello from ConnectionOwner (see ChatRefreshTest).
        if (route == Route.AWAY) assertEquals("m3", dev.export().session.cache.getValue(chat).last().text)
        if (route == Route.DROPPED) {
            assertEquals(0, dev.export().mac.eventReads)
            advanceTimeBy(500)
            assertTrue(dev.export().session.cache[chat].isNullOrEmpty())
            dev.execute(DevRequest.SetTransport(TransportMode.ACCEPT))
        }
        advanceUntilIdle()
        core.dispatch(Action.SelectThread(chat))
        task.cancel()
        val first = maxOf(1, last - if (route == Route.BUSY) 29 else 49)
        assertEquals((first..last).map { "m$it" }, core.state.messages.map { it.text })
        assertTrue(core.state.messages.last().complete)
        assertTrue(chat in core.state.chats.loaded)
        assertEquals(if (route == Route.BUSY) 0 else 1, dev.export().mac.eventReads)
        assertEquals(first > 1, core.state.olderAvailable)
        if (first > 1) {
            val all = core.dispatch(Action.LoadOlder)
            assertEquals((1..last).map { "m$it" }, all.messages.map { it.text })
            assertFalse(all.olderAvailable)
        }
    }
}
