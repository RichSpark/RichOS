package dev.richos.android.core

import dev.richos.android.core.dev.DevRequest
import dev.richos.android.core.dev.DevRuntime
import dev.richos.android.core.dev.Fixtures
import dev.richos.android.core.protocol.Row
import java.io.File
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

/** What another chat shows after the phone was away. */
class StaleChatsTest {
    private val vectors = Json.parseToJsonElement(File(System.getProperty("richos.conformance"), "chats-and-jobs.json").readText()).jsonObject
    private fun hello(extra: Map<String, JsonElement> = emptyMap()) = JsonObject(vectors.getValue("hello").jsonObject + mapOf(
        "capabilities" to JsonArray(listOf("text", "chats").map(::JsonPrimitive)), "thread_id" to JsonPrimitive("thr_lease")) + extra)
    private suspend fun RichCore.frame(name: String, body: JsonElement) = dispatch(Action.Receive("event: $name\ndata: $body\n\n"))
    private fun at(n: Int) = isoMillis(Fixtures.EPOCH + n * 1000L)
    private fun row(thread: String, n: Int) = Json.parseToJsonElement(
        """{"id":"$thread-$n","thread_id":"$thread","cursor":$n,"role":"rich","kind":"text","text":"m$n","created_at":"${at(n)}","state":"complete","complete":true}""")
    /** What phone/routes.rs recent_frames sends: the last 30 rows of a chat, more = older ones exist. */
    private fun recent(thread: String, last: Int) = buildJsonObject {
        put("thread_id", thread); put("messages", JsonArray((maxOf(1, last - 29)..last).map { row(thread, it) })); put("more", last > 30)
    }

    /** The Mac behaves as routes.rs does: `recent` frames only when the phone's own request asks. */
    private suspend fun RichCore.connect(catalogRows: Int, invoiceRows: Int) {
        val path = ConnectionOwner.eventsPath(state)
        val chats = hello().getValue("chats").jsonArray.map {
            if (it.jsonObject.getValue("id").jsonPrimitive.content != "thr_catalog") it
            else JsonObject(it.jsonObject + mapOf("last_at" to JsonPrimitive(at(catalogRows)), "last_words" to JsonPrimitive("m$catalogRows")))
        }
        frame("hello", hello(mapOf("chats" to JsonArray(chats), "messages" to JsonArray(listOf(row("thr_lease", 1))))))
        if ("recent=" in path) { frame("recent", recent("thr_catalog", catalogRows)); frame("recent", recent("thr_invoice", invoiceRows)) }
        dispatch(Action.Network(true))
    }

    private suspend fun withCatalog(size: Int): DevRuntime {
        val doc = Fixtures.fixture("offline")
        val rows = (1..size).map { Json.decodeFromJsonElement<Row>(row("thr_catalog", it)) }
        return DevRuntime.create(doc.copy(mac = doc.mac.copy(history = mapOf("thr_catalog" to rows))))
    }

    @Test fun aBusyChatHasNoHoleAfterRecent() = runTest {
        val dev = withCatalog(80)
        dev.core.frame("hello", hello())
        dev.core.dispatch(Action.SelectThread("thr_lease"))
        dev.core.frame("recent", recent("thr_catalog", 30))
        dev.core.connect(catalogRows = 80, invoiceRows = 2)
        val opened = dev.core.dispatch(Action.SelectThread("thr_catalog"))
        assertEquals((51L..80L).toList(), opened.messages.map { it.cursor })
        assertTrue(opened.olderAvailable)
        val back = dev.core.dispatch(Action.LoadOlder)
        assertEquals((1L..80L).toList(), back.messages.map { it.cursor })
        assertFalse(back.olderAvailable)
    }

    @Test fun overlappingPagesKeepTheBeginningOnlyOnce() = runTest {
        val core = DevRuntime.create().core
        core.frame("hello", hello())
        core.frame("recent", recent("thr_catalog", 30))
        core.frame("recent", recent("thr_catalog", 59))
        val opened = core.dispatch(Action.SelectThread("thr_catalog"))
        assertEquals((1L..59L).toList(), opened.messages.map { it.cursor })
        assertFalse(opened.olderAvailable)
    }

    @Test fun oneLiveRowDoesNotStandForAChatThatIsNotOnThePhone() = runTest {
        val dev = withCatalog(40)
        dev.core.frame("hello", hello())
        dev.core.dispatch(Action.SelectThread("thr_lease"))
        dev.core.frame("recent", recent("thr_invoice", 2))
        dev.core.dispatch(Action.Network(true))
        dev.core.frame("message", row("thr_catalog", 40))
        assertTrue("recent=" in ConnectionOwner.eventsPath(dev.core.state))
        val opened = dev.core.dispatch(Action.SelectThread("thr_catalog"))
        assertTrue(opened.missingHistory, "39 older messages are not on this phone")
        assertEquals("m40", opened.messages.single().text)
        val saved = dev.core.dispatch(Action.LoadOlder)
        assertFalse(saved.missingHistory)
        assertEquals((1L..40L).toList(), saved.messages.map { it.cursor })
        assertEquals(1, dev.export().mac.eventReads)
    }

    @Test fun aReplyWrittenWhileThePhoneWasAwayIsThereWhenItsChatIsOpened() = runTest {
        val dev = withCatalog(5)
        dev.core.frame("hello", hello())
        dev.core.dispatch(Action.SelectThread("thr_lease"))
        dev.core.connect(catalogRows = 3, invoiceRows = 2)
        assertEquals("m3", dev.core.dispatch(Action.SelectThread("thr_catalog")).messages.last().text)
        dev.core.dispatch(Action.SelectThread("thr_lease"))
        dev.core.dispatch(Action.Network(false))
        dev.execute(DevRequest.Restart)
        assertFalse("recent=" in ConnectionOwner.eventsPath(dev.core.state))
        dev.core.connect(catalogRows = 5, invoiceRows = 2)
        val opened = dev.core.dispatch(Action.SelectThread("thr_catalog"))
        assertEquals("m5", opened.currentChat?.lastWords)
        assertEquals("m3", opened.messages.last().text)
        // Same foreground request as the conversation screen.
        val request = assertNotNull(opened.newestPageRequest)
        dev.core.dispatch(request)
        assertEquals("m5", dev.core.state.messages.last().text)
        assertNull(dev.core.state.newestPageRequest)
        dev.core.dispatch(request)
        assertEquals(1, dev.export().mac.eventReads)
    }

    @Test fun newestPageDoesNotBridgeAGapOrReadInTheBackground() = runTest {
        val dev = withCatalog(100)
        dev.core.frame("hello", hello())
        dev.core.connect(catalogRows = 3, invoiceRows = 2)
        dev.core.connect(catalogRows = 100, invoiceRows = 2)
        val opened = dev.core.dispatch(Action.SelectThread("thr_catalog"))
        val request = assertNotNull(opened.newestPageRequest)
        dev.core.backgrounded()
        assertNull(dev.core.state.newestPageRequest)
        assertEquals("m3", dev.core.dispatch(request).messages.last().text)
        assertEquals(0, dev.export().mac.eventReads)
        dev.core.foregrounded()
        dev.core.dispatch(Action.Network(true))
        val page = dev.core.dispatch(request)
        assertEquals((51L..100L).toList(), page.messages.map { it.cursor })
        assertTrue(page.olderAvailable)
        assertEquals(1, dev.export().mac.eventReads)
    }
}
