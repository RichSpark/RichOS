package dev.richos.android.core

import dev.richos.android.core.dev.DevRuntime
import java.io.File
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class PhoneJobsTest {
    private val vectors = Json.parseToJsonElement(File(System.getProperty("richos.conformance"), "chats-and-jobs.json").readText()).jsonObject
    private val hello = JsonObject(vectors.getValue("hello").jsonObject + mapOf("capabilities" to JsonArray(vectors.getValue("capabilities").jsonObject.keys.map(::JsonPrimitive))))
    private val sequences = vectors.getValue("job").jsonObject.getValue("sequences").jsonArray
    private fun job(i: Int) = sequences.first().jsonObject["steps"]!!.jsonArray[i].jsonObject["mac_outcome"]!!.jsonObject.getValue("job")
    private suspend fun RichCore.show(job: JsonElement) = dispatch(Action.Receive("event: job\ndata: {\"thread_id\":\"thr_catalog\",\"job\":$job}\n\n"))
    private suspend fun phone() = DevRuntime.create().core.also {
        it.dispatch(Action.Receive("event: hello\ndata: $hello\n\n"))
        it.dispatch(Action.SelectThread("thr_catalog"))
    }

    @Test fun unavailableAppClearsStartingLiveAndOnReconnect() = runTest {
        val core = phone()
        core.show(job(0))
        assertNotNull(core.state.jobLine(inView = true))
        core.show(JsonNull)
        assertNull(core.state.jobLine(inView = true))
        core.show(job(0))
        core.dispatch(Action.Receive("event: hello\ndata: $hello\n\n"))
        assertNull(core.state.jobLine(inView = true))
    }

    @Test fun stopGoesFirstByShownId() = runTest {
        val core = phone()
        core.show(job(3))
        core.dispatch(Action.Compose("one"))
        core.dispatch(Action.Send)
        val id = job(3).jsonObject.getValue("id")
        val stop = parseAction("""{"type":"job-stop","id":$id}""")
        core.dispatch(stop)
        val queue = core.dispatch(stop).outbox
        assertEquals(listOf("job_stop", "text"), queue.map { it.kind })
        assertEquals(id, Json.parseToJsonElement(queue.first().wire!!).jsonObject["job_id"])
        assertEquals(listOf("one"), core.state.transcript.map { it.text })
    }

    @Test fun chosenTimeAndCardAreBoundToThePress() = runTest {
        val core = phone()
        core.show(job(1))
        val id = job(1).jsonObject["okay"]!!.jsonObject.getValue("id")
        fun time(n: Int) = parseAction("""{"type":"answer-okay","id":$id,"answer":"time","length":$n,"unit":"minutes"}""")
        assertFailsWith<CoreError> { core.dispatch(time(100)) }
        val item = core.dispatch(time(45)).outbox.single()
        val expected = vectors["okay"]!!.jsonObject["requests"]!!.jsonArray[1].jsonObject["request"]!!.jsonObject["body"]!!.jsonObject["utf8"]!!.jsonPrimitive.content
        assertEquals(expected.replace("01JCHATS0000000000000000K2", item.clientId), item.wire)
        core.show(job(2))
        assertEquals("Let Rich use your Mac for this job?", core.state.chats.answeredTitle)
        core.show(job(3))
        assertEquals("Let Rich use your Mac for this job?", core.state.chats.answeredTitle)
        assertFailsWith<CoreError> { core.dispatch(time(45)) }
    }

    @Test fun everyMacSequenceIsScopedToItsOwnChat() = runTest {
        for (sequence in sequences) {
            val core = phone()
            for (step in sequence.jsonObject.getValue("steps").jsonArray) {
                val expected = step.jsonObject["mac_outcome"]!!.jsonObject["job"]!!
                core.show(expected)
                val state = core.show(expected)
                val job = if (expected == JsonNull) null else CoreJson.decodeFromJsonElement(MacJob.serializer(), expected)
                assertEquals(job, state.chatJob)
                assertNull(core.dispatch(Action.SelectThread("thr_lease")).chatJob)
                core.dispatch(Action.SelectThread("thr_catalog"))
            }
        }
    }

    @Test fun signedPreviewTargets() {
        val pictures = vectors.getValue("previews").jsonObject
        for (name in listOf("small_picture", "okay_picture")) {
            val target = pictures.getValue(name).jsonObject.getValue("target").jsonPrimitive.content
            val file = target.substringAfter("file_id=").substringBefore("&")
            assertEquals(target, RichFileRule.preview(file, "thr_catalog"))
        }
    }

    @Test fun eachAnswerMatchesItsSharedRequest() {
        for (example in vectors["okay"]!!.jsonObject["requests"]!!.jsonArray) {
            val expected = example.jsonObject["request"]!!.jsonObject["body"]!!.jsonObject["utf8"]!!.jsonPrimitive.content
            val fields = Json.parseToJsonElement(expected).jsonObject
            fun field(name: String) = fields[name]?.jsonPrimitive?.content
            val card = CoreJson.decodeFromJsonElement(MacJob.serializer(), job(if (field("okay_id")!!.endsWith("02")) 9 else 1))
            val answer = Action.AnswerOkay(field("okay_id")!!, field("answer")!!, field("length")?.toInt(), field("unit"))
            assertEquals(expected, card.press(field("client_id")!!, answer, "").wire)
        }
    }
}
