package dev.richos.android.core

import dev.richos.android.core.protocol.Http
import dev.richos.android.core.protocol.HttpRequest
import dev.richos.android.core.protocol.HttpResponse
import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The client rules for the hosted update notice (richos/mobile/service/README.md "Targets";
 * richos/mobile/core/updates.js), as the release app applies them to
 * `GET https://updates.richos.ceo/v1/policy/android-native`.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class UpdatePolicyTest {
    private val t0 = Instant.parse("2026-12-12T18:00:00Z").toEpochMilli()
    private fun iso(ms: Long) = Instant.ofEpochMilli(ms).toString()
    private val client = UpdateClient("dev.richos.connect", "1.0.0", "500000", 34)

    private fun policy(
        revision: Long = 10,
        severity: String = "banner",
        target: String? = "android-native",
        issued: Long = t0 - 60_000,
        expires: Long = t0 + 7_200_000,
        allowDismiss: Boolean = true,
        latest: Boolean = true,
        latestVersion: String = "1.1.0",
        latestBuild: String = "510000",
        packageName: String = "dev.richos.connect",
        minimumSdk: Int = 29,
        minimum: Pair<String, String>? = null,
        blocked: List<String> = emptyList(),
        recording: Boolean? = null,
        extra: (kotlinx.serialization.json.JsonObjectBuilder.() -> Unit) = {},
    ): JsonObject = buildJsonObject {
        put("schema", 1)
        put("revision", revision)
        put("issuedAt", iso(issued))
        put("expiresAt", iso(expires))
        put("severity", severity)
        put("title", "RichConnect 1.1")
        put("message", "Faster voice messages.")
        put("allowDismiss", allowDismiss)
        put("remindAfterSeconds", 3600)
        target?.let { put("target", it) }
        if (latest) putJsonObject("latest") {
            put("packageName", packageName)
            put("version", latestVersion)
            put("build", latestBuild)
            put("minimumSdk", minimumSdk)
            put("verifiedAt", iso(issued - 60_000))
        }
        minimum?.let { (v, b) -> putJsonObject("minimum") { put("version", v); put("build", b) } }
        if (blocked.isNotEmpty()) putJsonArray("blockedBuilds") { blocked.forEach { add(JsonPrimitive(it)) } }
        recording?.let { putJsonObject("features") { put("recording", it) } }
        extra()
    }

    private fun decide(p: JsonObject, c: UpdateClient = client, now: Long = t0, dismissal: UpdateDismissal? = null, busy: Boolean = false) =
        UpdateRules.evaluate(UpdateRules.validate(p), c, now, dismissal, busy)

    @Test
    fun `the record the live service serves today parses and asks for nothing`() {
        // Captured 2026-12-12 from https://updates.richos.ceo/v1/policy/android-native (revision 3).
        val live = """{"schema":1,"revision":3,"issuedAt":"2026-12-12T17:35:24.237Z","expiresAt":"2026-12-13T16:35:24.237Z","severity":"none","title":"","message":"","allowDismiss":true,"remindAfterSeconds":60,"target":"android-native"}"""
        val p = UpdateRules.parse(live)
        assertEquals(3, p.revision)
        val d = UpdateRules.evaluate(p, client, t0, null)
        assertEquals("none", d.mode)
        assertEquals(Action.UpdatePolicy(null, voicePaused = false), d.action())
    }

    @Test
    fun `a policy for another app, or for no app, is refused`() {
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(target = "ios-native")) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(target = null)) }
    }

    @Test
    fun `invalid policies are refused as the service refuses them`() {
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(expires = t0 + 90_000_000)) } // over 24 h
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(severity = "loud")) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(latest = false)) } // a notice with no release
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(latestBuild = "0")) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(minimumSdk = 20)) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(minimum = "1.2.0" to "1")) } // above the replacement
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy(blocked = listOf("1.1.0+510000"))) } // replacement blocked
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy { put("revision", 0) }) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(policy { putJsonObject("features") { put("photos", false) } }) }
        // An App Store listing in an Android record.
        assertFailsWith<IllegalArgumentException> {
            UpdateRules.validate(policy { putJsonObject("latest") { put("appId", "1234567"); put("packageName", "dev.richos.connect") } })
        }
    }

    @Test
    fun `versions and builds compare numerically`() {
        assertEquals(1, UpdateRules.compare("1.10", "1.9"))
        assertEquals(0, UpdateRules.compare("1.0", "1.0.0"))
        assertEquals(-1, UpdateRules.compare("1.0.0", "1.0.1"))
        assertFailsWith<IllegalArgumentException> { UpdateRules.compare("1.0.0-dev", "1") }
    }

    @Test
    fun `a notice reaches only an older build of this package on a supported API level`() {
        assertEquals("banner", decide(policy()).mode)
        assertEquals("1.1.0", decide(policy()).version)
        assertEquals("none", decide(policy(), client.copy(version = "1.1.0", build = "510000")).mode) // already updated
        assertEquals("banner", decide(policy(), client.copy(version = "1.1.0", build = "509999")).mode) // same version, lower code
        assertEquals("none", decide(policy(), client.copy(packageName = "dev.richos.connect.perf")).mode) // the test copy
        assertEquals("none", decide(policy(minimumSdk = 35)).mode) // the replacement needs a newer Android
        assertEquals("none", decide(policy(), client.copy(version = "1.0.0-dev")).mode) // a development build
        assertEquals("none", decide(policy(severity = "none")).mode)
        assertEquals("dialog", decide(policy(severity = "dialog")).mode)
    }

    @Test
    fun `a build numbered from its commit time compares right against the earlier minute-numbered builds`() {
        // app/build.gradle.kts AppBuildNumber: seconds from 2026-01-01T00:00Z to the app's newest commit
        // (2026-12-12T20:09:33Z here), where bundles were numbered in minutes since then (about 500,000).
        val installed = client.copy(version = "1.0.1", build = "29880573")
        assertEquals("none", decide(policy(latestVersion = "1.0.1", latestBuild = "510000"), installed).mode)
        assertEquals("banner", decide(policy(latestVersion = "1.0.1", latestBuild = "29880574"), installed).mode)
        assertEquals("none", decide(policy(latestVersion = "1.0.1", latestBuild = "29880573"), installed).mode)
    }

    @Test
    fun `blocking blocks only affected builds, and other eligible builds get a dialog`() {
        val below = decide(policy(severity = "blocking", minimum = "1.0.1" to "1"))
        assertEquals("blocking", below.mode)
        assertTrue(below.blocked)
        assertFalse(below.dismissible)
        assertEquals(UpdateNotice.Prominence.REQUIRED, below.action().notice!!.prominence)
        val listed = decide(policy(severity = "blocking", blocked = listOf("1.0.0+500000")))
        assertEquals("blocking", listed.mode)
        val unaffected = decide(policy(severity = "blocking", minimum = "1.0.0" to "1"))
        assertEquals("dialog", unaffected.mode)
        assertFalse(unaffected.blocked)
    }

    @Test
    fun `an expired policy, or one issued too far ahead, releases everything`() {
        val block = policy(severity = "blocking", minimum = "1.0.1" to "1", recording = false)
        val expired = decide(block, now = t0 + 7_200_000)
        assertTrue(expired.expired)
        assertEquals(Action.UpdatePolicy(null, voicePaused = false), expired.action())
        assertEquals("none", decide(policy(issued = t0 + 301_000, expires = t0 + 3_600_000)).mode)
        assertEquals("banner", decide(policy(issued = t0 + 299_000, expires = t0 + 3_600_000)).mode) // inside the 5-minute allowance
    }

    @Test
    fun `Later hides a dismissible notice for that revision until its reminder, and a recording holds it`() {
        val d = UpdateDismissal(10, t0 + 1000)
        assertEquals("none", decide(policy(), dismissal = d).mode)
        assertEquals("banner", decide(policy(), dismissal = d, now = t0 + 1000).mode)
        assertEquals("banner", decide(policy(revision = 11), dismissal = d).mode) // a new revision shows again
        assertEquals("dialog", decide(policy(severity = "dialog", allowDismiss = false), dismissal = d).mode)
        assertFalse(decide(policy(severity = "dialog", allowDismiss = false)).action().notice!!.dismissible)
        assertEquals("none", decide(policy(), busy = true).mode)
        assertEquals("blocking", decide(policy(severity = "blocking", minimum = "1.0.1" to "1"), busy = true).mode)
    }

    @Test
    fun `the recording switch pauses voice, with or without a notice`() {
        assertEquals(Action.UpdatePolicy(null, voicePaused = true), decide(policy(severity = "none", latest = false, recording = false)).action())
    }

    // --- the controller: one GET, the cache, the cadence ---------------------------------------

    private class Wire(var status: Int = 200, var body: String = "", var down: Boolean = false) : Http {
        val requests = mutableListOf<HttpRequest>()
        override suspend fun send(request: HttpRequest): HttpResponse {
            requests += request
            if (down) throw IOException("no route")
            return HttpResponse(status, emptyMap(), body.toByteArray())
        }
    }

    private class Saved(var text: String? = null) : UpdateCache {
        override suspend fun load() = text
        override suspend fun save(text: String) { this.text = text }
    }

    private class Now(var ms: Long) : Clock { override fun now() = ms }

    private fun checker(wire: Wire, saved: Saved, now: Now, applied: MutableList<Action.UpdatePolicy>, c: UpdateClient = client) =
        UpdateChecker(wire, saved, now, c) { applied += it }

    @Test
    fun `it asks the android-native route with a bare GET and shows the notice`() = runTest {
        val wire = Wire(body = policy().toString())
        val applied = mutableListOf<Action.UpdatePolicy>()
        assertTrue(checker(wire, Saved(), Now(t0), applied).check())
        val r = wire.requests.single()
        assertEquals("GET", r.method)
        assertEquals("https://updates.richos.ceo/v1/policy/android-native", r.url)
        assertTrue(r.headers.isEmpty())
        assertNull(r.body)
        assertEquals(UpdateNotice(UpdateNotice.Prominence.BANNER, "1.1.0", "Faster voice messages."), applied.last().notice)
    }

    @Test
    fun `an equal or lower revision is ignored, and a refused answer keeps the last valid policy`() = runTest {
        val wire = Wire(body = policy(revision = 10).toString())
        val applied = mutableListOf<Action.UpdatePolicy>()
        val u = checker(wire, Saved(), Now(t0), applied)
        assertTrue(u.check())
        wire.body = policy(revision = 10, severity = "dialog").toString()
        assertFalse(u.check())
        wire.body = policy(revision = 9, severity = "dialog").toString()
        assertFalse(u.check())
        wire.body = policy(revision = 12, target = "ios-native").toString()
        assertFalse(u.check())
        wire.status = 503; wire.body = """{"error":"no_policy"}"""
        assertFalse(u.check())
        wire.down = true
        assertFalse(u.check())
        assertEquals(10, u.revision())
        assertEquals(UpdateNotice.Prominence.BANNER, applied.last().notice!!.prominence)
        wire.down = false; wire.status = 200; wire.body = policy(revision = 11, severity = "dialog").toString()
        assertTrue(u.check())
        assertEquals(UpdateNotice.Prominence.DIALOG, applied.last().notice!!.prominence)
    }

    @Test
    fun `a policy already expired when it arrives is refused`() = runTest {
        val wire = Wire(body = policy(issued = t0 - 7_200_000, expires = t0 - 1).toString())
        val u = checker(wire, Saved(), Now(t0), mutableListOf())
        assertFalse(u.check())
        assertEquals(0, u.revision())
    }

    @Test
    fun `the last valid policy survives a restart, offline, and its expiry releases the block`() = runTest {
        val saved = Saved()
        val now = Now(t0)
        checker(Wire(body = policy(severity = "blocking", minimum = "1.0.1" to "1", recording = false).toString()), saved, now, mutableListOf()).check()
        // A new process with no network: the saved policy blocks at once.
        val applied = mutableListOf<Action.UpdatePolicy>()
        val restarted = checker(Wire(down = true), saved, now, applied)
        restarted.open()
        assertEquals(UpdateNotice.Prominence.REQUIRED, applied.last().notice!!.prominence)
        assertTrue(applied.last().voicePaused)
        // The service stays unreachable past the policy's expiry: nothing is blocked any more.
        now.ms = t0 + 7_200_000
        restarted.check()
        assertEquals(Action.UpdatePolicy(null, voicePaused = false), applied.last())
    }

    @Test
    fun `a saved record for another service address, or an unreadable one, has no authority`() = runTest {
        val saved = Saved()
        checker(Wire(body = policy().toString()), saved, Now(t0), mutableListOf()).check()
        val other = UpdateChecker(Wire(down = true), saved, Now(t0), client, url = "https://elsewhere.example/v1/policy/android-native") { }
        assertEquals(0, other.revision())
        assertEquals(0, checker(Wire(down = true), Saved("{not json"), Now(t0), mutableListOf()).revision())
    }

    @Test
    fun `Later is kept across a restart until the reminder, and refused where the policy forbids it`() = runTest {
        val saved = Saved()
        val now = Now(t0)
        val applied = mutableListOf<Action.UpdatePolicy>()
        val u = checker(Wire(body = policy().toString()), saved, now, applied)
        u.check()
        assertTrue(u.dismiss())
        assertNull(applied.last().notice)
        val again = mutableListOf<Action.UpdatePolicy>()
        checker(Wire(down = true), saved, now, again).open()
        assertNull(again.last().notice)
        now.ms = t0 + 3_600_000 // the reminder (an hour) is due; the policy is still valid
        checker(Wire(down = true), saved, now, again).open()
        assertEquals(UpdateNotice.Prominence.BANNER, again.last().notice!!.prominence)

        val strict = checker(Wire(body = policy(revision = 20, severity = "dialog", allowDismiss = false).toString()), Saved(), Now(t0), applied)
        strict.check()
        assertFalse(strict.dismiss())
        assertEquals(UpdateNotice.Prominence.DIALOG, applied.last().notice!!.prominence)
    }

    @Test
    fun `Later outlives an hourly renewal of the same notice and resets on the operator's next notice`() = runTest {
        // A renewal (service/policy-renew.mjs) is a newer revision carrying `notice`, the publication it continues.
        fun renewal(revision: Long, notice: Long) = policy(revision = revision) { put("notice", notice) }
        val wire = Wire(body = policy(revision = 5).toString())
        val saved = Saved()
        val applied = mutableListOf<Action.UpdatePolicy>()
        val u = checker(wire, saved, Now(t0), applied)
        assertTrue(u.check())
        assertTrue(u.dismiss())
        assertNull(applied.last().notice)
        wire.body = renewal(6, 5).toString()
        assertTrue(u.check())
        assertEquals(6, u.revision())
        assertNull(applied.last().notice, "a renewal must not bring back a notice the user put off")
        // Kept across a restart too.
        val again = mutableListOf<Action.UpdatePolicy>()
        checker(Wire(down = true), saved, Now(t0), again).open()
        assertNull(again.last().notice)
        wire.body = policy(revision = 8).toString()
        assertTrue(u.check())
        assertEquals(UpdateNotice.Prominence.BANNER, applied.last().notice!!.prominence, "an operator's new notice shows again")
        // "Later" pressed on a renewal applies to the notice it continues, later renewals included.
        wire.body = renewal(9, 8).toString()
        assertTrue(u.check())
        assertTrue(u.dismiss())
        wire.body = renewal(10, 8).toString()
        assertTrue(u.check())
        assertNull(applied.last().notice)
        assertEquals("none", decide(renewal(11, 8), dismissal = UpdateDismissal(8, t0 + 1000)).mode)
        // As the service refuses it (policy-store.mjs `validateTargeted`): `notice` names an earlier revision.
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(renewal(8, 8)) }
        assertFailsWith<IllegalArgumentException> { UpdateRules.validate(renewal(8, 0)) }
    }

    @Test
    fun `while on screen it checks at once and then every 60 seconds, and nothing after it is canceled`() = runTest {
        val wire = Wire(body = policy().toString())
        val u = checker(wire, Saved(), Now(t0), mutableListOf())
        val job = launch { u.whileOnScreen() }
        runCurrent()
        assertEquals(1, wire.requests.size)
        advanceTimeBy(59_999); runCurrent()
        assertEquals(1, wire.requests.size)
        advanceTimeBy(1); runCurrent()
        assertEquals(2, wire.requests.size)
        job.cancel()
        advanceTimeBy(600_000); runCurrent()
        assertEquals(2, wire.requests.size)
    }

    // --- what the policy holds back (review rv-20261212T184829Z-d62e1c38-da74) -------------------

    private fun delivered(rt: dev.richos.android.core.dev.DevRuntime, id: String) = rt.export().receipts.count { it.clientId == id }

    @Test
    fun `a required update holds the outbox, Send and a share, keeps all of it, and its release sends it`() = runTest {
        val rt = dev.richos.android.core.dev.DevRuntime.create(dev.richos.android.core.dev.Fixtures.fixture("queued"))
        rt.core.dispatch(Action.UpdatePolicy(UpdateNotice(UpdateNotice.Prominence.REQUIRED, "1.1.0", "Install the update.")))
        rt.core.dispatch(Action.Sync)
        assertEquals(0, delivered(rt, "mobile-1"))
        assertEquals(listOf("mobile-1"), rt.core.state.outbox.map { it.clientId })
        assertNull(rt.core.state.dueInMs) // nothing is owed a try, so the app's timer does not spin
        rt.core.dispatch(Action.Share("share-held", "general", "Shared while blocked", emptyList()))
        assertEquals(0, delivered(rt, "share-held"))
        assertTrue(rt.core.state.outbox.any { it.clientId == "share-held" })
        rt.core.dispatch(Action.Compose("Typed while blocked"))
        assertFailsWith<CoreError> { rt.core.dispatch(Action.Send) }
        assertEquals("Typed while blocked", rt.core.state.draft)
        // A newer revision (or the block's expiry) lets everything go, in order.
        rt.core.dispatch(Action.UpdatePolicy(null))
        rt.core.dispatch(Action.Sync)
        assertEquals(1, delivered(rt, "mobile-1"))
        assertEquals(1, delivered(rt, "share-held"))
    }

    @Test
    fun `the text switch holds typed messages and keeps the draft`() = runTest {
        val rt = dev.richos.android.core.dev.DevRuntime.create(dev.richos.android.core.dev.Fixtures.fixture("online"))
        val noText = policy(severity = "none", latest = false) { putJsonObject("features") { put("text", false) } }
        val u = UpdateChecker(Wire(body = noText.toString()), Saved(), Now(t0), client) { rt.core.dispatch(it) }
        assertTrue(u.check())
        rt.core.dispatch(Action.Compose("Draft under text:false"))
        assertFailsWith<CoreError> { rt.core.dispatch(Action.Send) }
        assertEquals("Draft under text:false", rt.core.state.draft)
        assertTrue(rt.export().receipts.isEmpty())
    }

    @Test
    fun `an expired block is released on its own expiry while a request is still hanging`() = runTest {
        var requests = 0
        val hanging = Http {
            if (++requests == 1) HttpResponse(200, emptyMap(), policy(severity = "blocking", minimum = "1.0.1" to "1", expires = t0 + 65_000).toString().toByteArray())
            else { kotlinx.coroutines.delay(30_000); throw IOException("read timed out") }
        }
        val applied = mutableListOf<Action.UpdatePolicy>()
        val u = UpdateChecker(hanging, Saved(), { t0 + testScheduler.currentTime }, client) { applied += it }
        val job = launch { u.whileOnScreen() }
        runCurrent()
        assertEquals(UpdateNotice.Prominence.REQUIRED, applied.last().notice!!.prominence)
        advanceTimeBy(65_001); runCurrent() // request #2 started at +60 s and hangs until +90 s
        assertEquals(2, requests)
        assertEquals(Action.UpdatePolicy(null), applied.last())
        job.cancel()
    }

    @Test
    fun `on a return to the screen an expired block is released before any request answers`() = runTest {
        val saved = Saved()
        checker(Wire(body = policy(severity = "blocking", minimum = "1.0.1" to "1", expires = t0 + 60_000).toString()), saved, Now(t0), mutableListOf()).check()
        val hanging = Http { kotlinx.coroutines.delay(30_000); throw IOException("read timed out") }
        val applied = mutableListOf<Action.UpdatePolicy>()
        val u = UpdateChecker(hanging, saved, { t0 + 120_000 + testScheduler.currentTime }, client) { applied += it }
        val job = launch { u.whileOnScreen() }
        runCurrent()
        assertEquals(Action.UpdatePolicy(null), applied.last())
        job.cancel()
    }

    @Test
    fun `a required update arriving during a recording stops it and keeps it, never sends it`() = runTest {
        val rt = dev.richos.android.core.dev.DevRuntime.create(dev.richos.android.core.dev.Fixtures.fixture("online"))
        rt.core.dispatch(Action.MicrophonePermission(Microphone.GRANTED))
        rt.core.dispatch(Action.VoiceStartLocked("recording", 350.0, rt.export().now))
        assertEquals(VoicePhase.LOCKED, rt.core.state.voice?.phase)
        rt.core.dispatch(Action.UpdatePolicy(UpdateNotice(UpdateNotice.Prominence.REQUIRED, "1.1.0", "Install the update.")))
        assertEquals(UpdateNotice.Prominence.REQUIRED, rt.core.state.update?.prominence)
        assertTrue(rt.core.state.voice == null || rt.core.state.voice?.phase == VoicePhase.ENDING)
        assertEquals(listOf("recording"), rt.core.state.keptRecordings.map { it.id })
        assertTrue("stop:recording:keep" in rt.export().recorder, rt.export().recorder.toString())
        assertTrue(rt.export().receipts.isEmpty())
    }
}
