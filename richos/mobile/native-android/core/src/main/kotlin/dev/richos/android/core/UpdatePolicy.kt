package dev.richos.android.core

import dev.richos.android.core.protocol.Http
import dev.richos.android.core.protocol.HttpRequest
import java.io.IOException
import java.math.BigDecimal
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonObject

// The hosted update notice for this app (richos/mobile/service/README.md, "Hosted service" and
// "Targets"): `GET https://updates.richos.ceo/v1/policy/android-native`, nothing else sent. The
// rules are the shared ones, `richos/mobile/core/updates.js` (`validate`, `evaluate`,
// `createController`), with the Android release fields the service itself checks
// (`service/policy-store.mjs` `validateAndroid`): a Google Play package and version code instead of
// an App Store listing. The service evaluates no Android client; this file does.

/** This installed app, as a policy compares it: its package, versionName, versionCode and API level. */
data class UpdateClient(val packageName: String, val version: String, val build: String, val sdk: Int)

/** A Google Play release the operator verified as downloadable (`latest`). */
data class PlayRelease(val packageName: String, val version: String, val build: String, val minimumSdk: Int, val verifiedAt: Long)

/** A validated `android-native` policy: only what the rules read, plus the record itself for the cache. */
data class AndroidUpdatePolicy(
    val revision: Long,
    val issuedAt: Long,
    val expiresAt: Long,
    val severity: String,
    val title: String,
    val message: String,
    val allowDismiss: Boolean,
    val remindAfterSeconds: Long,
    val features: Map<String, Boolean>,
    val latest: PlayRelease?,
    val minimum: Pair<String, String>?,
    val blockedBuilds: List<String>,
    val record: JsonObject,
    /**
     * The notice "Later" applies to: `notice` on an hourly renewal (service/policy-renew.mjs), the
     * operator's publication it continues, else [revision]. A renewal keeps "Later"; a new notice resets it.
     */
    val notice: Long = revision,
)

/** "Later" on a notice: hidden until [until] (`remindAfterSeconds` later). [revision] is the notice's ([AndroidUpdatePolicy.notice]). */
@Serializable
data class UpdateDismissal(val revision: Long, val until: Long)

/** What a policy means for this app now (`updates.js` `evaluate`). */
data class UpdateDecision(
    /** `none`, `banner`, `dialog` or `blocking`. */
    val mode: String = "none",
    val blocked: Boolean = false,
    val text: Boolean = true,
    val recording: Boolean = true,
    val dismissible: Boolean = false,
    val expired: Boolean = false,
    val version: String? = null,
    val message: String = "",
) {
    /** The core's action for it: the notice at its prominence, and voice or typed messages paused by the policy's switches. */
    fun action(): Action.UpdatePolicy {
        val prominence = when (mode) {
            "banner" -> UpdateNotice.Prominence.BANNER
            "dialog" -> UpdateNotice.Prominence.DIALOG
            "blocking" -> UpdateNotice.Prominence.REQUIRED
            else -> null
        }
        val notice = if (prominence != null && version != null) UpdateNotice(prominence, version, message, dismissible) else null
        return Action.UpdatePolicy(notice, voicePaused = !recording, textPaused = !text)
    }
}

object UpdateRules {
    /** This app's record on the service; any other target is refused. */
    const val TARGET = "android-native"
    const val URL = "https://updates.richos.ceo/v1/policy/$TARGET"

    /** A policy issued further ahead than this is refused (`updates.js`: `issuedAt > now + 300000`). */
    const val CLOCK_SKEW_MS = 300_000L
    private const val DAY_MS = 86_400_000L
    private const val MAX_SAFE = 9_007_199_254_740_991L

    /** Far above any valid policy (a 1,200-character message and 100 blocked builds); refused unread. */
    const val MAX_BODY_BYTES = 64 * 1024

    private val NUMERIC = Regex("^\\d+(\\.\\d+){0,3}$")
    private val BLOCKED = Regex("^\\d+(\\.\\d+){0,3}\\+\\d+(\\.\\d+){0,3}$")
    private val PACKAGE = Regex("^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$")
    private val VERSION_CODE = Regex("^[1-9]\\d{0,9}$")
    private val SEVERITIES = setOf("none", "banner", "dialog", "blocking")

    private fun fail(why: String): Nothing = throw IllegalArgumentException(why)

    private fun version(value: String): List<Long> {
        if (!NUMERIC.matches(value) || value.length > 40) fail("Invalid numeric version")
        return value.split('.').map { part -> part.toBigInteger().takeIf { it <= MAX_SAFE.toBigInteger() }?.toLong() ?: fail("Invalid numeric version") }
    }

    /** Marketing versions and builds compare numerically, part by part; a missing part is 0. */
    fun compare(a: String, b: String): Int {
        val x = version(a)
        val y = version(b)
        for (i in 0 until maxOf(x.size, y.size)) {
            val l = x.getOrElse(i) { 0 }
            val r = y.getOrElse(i) { 0 }
            if (l != r) return if (l > r) 1 else -1
        }
        return 0
    }

    private fun releaseCompare(aVersion: String, aBuild: String, bVersion: String, bBuild: String) =
        compare(aVersion, bVersion).takeIf { it != 0 } ?: compare(aBuild, bBuild)

    private fun string(e: JsonElement?): String? = (e as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** A JSON number that is a whole number (JavaScript's `Number.isInteger`), within [range]. */
    private fun integer(e: JsonElement?, range: LongRange = 0L..MAX_SAFE): Long? {
        val p = e as? JsonPrimitive ?: return null
        if (p.isString || p is JsonNull) return null
        val n = p.content.toBigDecimalOrNull() ?: return null
        if (n.signum() != 0 && n.stripTrailingZeros().scale() > 0) return null
        if (n < BigDecimal(range.first) || n > BigDecimal(range.last)) return null
        return n.toLong()
    }

    private fun bool(e: JsonElement?): Boolean? = (e as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull

    /** An ISO-8601 time in milliseconds, or null (`Date.parse` NaN). */
    private fun time(e: JsonElement?): Long? {
        val s = string(e) ?: return null
        return try {
            Instant.parse(s).toEpochMilli()
        } catch (_: DateTimeParseException) {
            try { OffsetDateTime.parse(s).toInstant().toEpochMilli() } catch (_: DateTimeParseException) { null }
        }
    }

    private fun present(e: JsonElement?) = e != null && e !is JsonNull

    /** Parses the service's answer; anything that is not one valid `android-native` policy is refused. */
    fun parse(text: String): AndroidUpdatePolicy {
        val element = try { Json.parseToJsonElement(text) } catch (e: SerializationException) { fail("Not JSON: ${e.message}") }
        return validate(element as? JsonObject ?: fail("Not a policy object"))
    }

    /** `updates.js` `validate` with `policy-store.mjs` `validateAndroid`, plus the client's own rule: the target is this app. */
    fun validate(p: JsonObject): AndroidUpdatePolicy {
        if (string(p["target"]) != TARGET) fail("The policy is for another app")
        val revision = integer(p["revision"], 1L..MAX_SAFE)
        if (integer(p["schema"]) != 1L || revision == null) fail("Invalid update policy revision")
        val issued = time(p["issuedAt"])
        val expires = time(p["expiresAt"])
        if (issued == null || expires == null || expires <= issued || expires - issued > DAY_MS) fail("Policy lifetime must be at most 24 hours")
        val severity = string(p["severity"])?.takeIf { it in SEVERITIES } ?: fail("Invalid update prominence")
        val title = string(p["title"])?.takeIf { it.length <= 100 } ?: fail("Invalid update copy")
        val message = string(p["message"])?.takeIf { it.length <= 1200 } ?: fail("Invalid update copy")
        val allowDismiss = bool(p["allowDismiss"]) ?: fail("Invalid update reminder")
        val remind = integer(p["remindAfterSeconds"], 60L..604_800L) ?: fail("Invalid update reminder")

        val blocked = if (!present(p["blockedBuilds"])) emptyList() else {
            val list = p["blockedBuilds"] as? JsonArray ?: fail("Invalid blocked builds")
            if (list.size > 100) fail("Invalid blocked builds")
            list.map { string(it)?.takeIf(BLOCKED::matches) ?: fail("Invalid blocked builds") }
        }
        val features = if (!present(p["features"])) emptyMap() else {
            val o = p["features"] as? JsonObject ?: fail("Invalid feature switches")
            o.mapValues { (k, v) -> if (k != "text" && k != "recording") fail("Invalid feature switches"); bool(v) ?: fail("Invalid feature switches") }
        }

        val latest = if (!present(p["latest"])) null else {
            val r = p["latest"] as? JsonObject ?: fail("Invalid verified Google Play release")
            if ("appId" in r || "storefronts" in r) fail("Invalid verified Google Play release")
            val pkg = string(r["packageName"])?.takeIf(PACKAGE::matches) ?: fail("Invalid verified Google Play release")
            val v = string(r["version"]) ?: fail("Invalid numeric version")
            version(v)
            val build = string(r["build"])?.takeIf { VERSION_CODE.matches(it) && it.toLong() <= 2_100_000_000L } ?: fail("Invalid Android version code")
            val sdk = integer(r["minimumSdk"], 21L..99L) ?: fail("Invalid minimum Android API level")
            val verified = time(r["verifiedAt"])
            if (verified == null || verified > issued || issued - verified > DAY_MS) fail("Release availability needs recent verification")
            PlayRelease(pkg, v, build, sdk.toInt(), verified)
        }
        if (severity != "none" && latest == null) fail("An update notice needs a verified replacement")
        val minimum = if (!present(p["minimum"])) null else {
            val m = p["minimum"] as? JsonObject ?: fail("Invalid minimum version")
            val v = string(m["version"]) ?: fail("Invalid numeric version")
            val b = string(m["build"]) ?: fail("Invalid numeric version")
            version(v); version(b)
            if (latest == null || releaseCompare(v, b, latest.version, latest.build) > 0) fail("The verified replacement must satisfy the minimum version")
            v to b
        }
        if (latest != null && "${latest.version}+${latest.build}" in blocked) fail("The replacement build cannot also be blocked")
        // `policy-store.mjs` `validateTargeted`: only a renewal carries `notice`, an earlier revision.
        val notice = if (!present(p["notice"])) revision else integer(p["notice"], 1L until revision) ?: fail("Invalid renewed notice")
        return AndroidUpdatePolicy(revision, issued, expires, severity, title, message, allowDismiss, remind, features, latest, minimum, blocked, p, notice)
    }

    /** True when [now] is inside the policy's validity, with the five-minute allowance for a phone clock behind. */
    fun current(policy: AndroidUpdatePolicy, now: Long) = policy.issuedAt <= now + CLOCK_SKEW_MS && policy.expiresAt > now

    /**
     * `updates.js` `evaluate`. A notice reaches only an older build of the same package on an API
     * level the replacement supports; blocking blocks only a build below the minimum or listed as
     * blocked, and other eligible builds get a dialog. An expired policy releases everything. "Later"
     * hides a dismissible notice, renewals included, until its reminder is due; a recording in progress
     * ([busy]) holds every notice that does not block.
     */
    fun evaluate(policy: AndroidUpdatePolicy?, client: UpdateClient, now: Long, dismissal: UpdateDismissal?, busy: Boolean = false): UpdateDecision {
        if (policy == null) return UpdateDecision()
        if (!current(policy, now)) return UpdateDecision(expired = true)
        val base = UpdateDecision(text = policy.features["text"] ?: true, recording = policy.features["recording"] ?: true, message = policy.message)
        val latest = policy.latest ?: return base
        // A build whose own version is not numeric (a development build's "-dev") is never offered one.
        val older = try { releaseCompare(client.version, client.build, latest.version, latest.build) < 0 } catch (_: IllegalArgumentException) { false }
        val available = client.packageName == latest.packageName && client.sdk >= latest.minimumSdk && older
        if (!available || policy.severity == "none") return base
        val below = policy.minimum?.let { (v, b) -> releaseCompare(client.version, client.build, v, b) < 0 } ?: false
        val affected = below || "${client.version}+${client.build}" in policy.blockedBuilds
        val blocked = policy.severity == "blocking" && affected
        val mode = if (blocked) "blocking" else if (policy.severity == "blocking") "dialog" else policy.severity
        val dismissible = !blocked && policy.allowDismiss
        val held = !blocked && (busy || (dismissible && dismissal?.revision == policy.notice && dismissal.until > now))
        return base.copy(mode = if (held) "none" else mode, blocked = blocked, dismissible = dismissible, version = latest.version)
    }
}

/** Where the last valid policy and the reminder are kept across restarts. Null: nothing saved yet. */
interface UpdateCache {
    suspend fun load(): String?

    suspend fun save(text: String)
}

/** The saved record (`updates.js` `ports.save`): which service it came from, the policy, the reminder. */
@Serializable
data class UpdateCacheRecord(val authority: String, val policy: JsonObject? = null, val dismissal: UpdateDismissal? = null)

/**
 * `updates.js` `createController` for this app. [open] shows what the saved policy says now, before
 * any network; [check] asks the service once; [whileOnScreen] checks now and then every
 * [FALLBACK_MS] for as long as the caller keeps it running (only while the app is on screen: nothing
 * here runs in the background), and beside those checks, never behind one, re-decides at the held
 * policy's own times: its expiry (`updates.js` `scheduleExpiry`), the moment it becomes current and
 * the end of a "Later". Each result reaches the core through [apply] as `update-policy`.
 *
 * A refused answer (not 200, not JSON, another target, invalid, already expired or issued too far
 * ahead) changes nothing: the last valid policy stays, without its expiry extended, and once that
 * passes it releases any block. An equal or lower revision is ignored.
 */
class UpdateChecker(
    private val http: Http,
    private val cache: UpdateCache,
    private val clock: Clock,
    private val client: UpdateClient,
    private val url: String = UpdateRules.URL,
    private val apply: suspend (Action.UpdatePolicy) -> Unit,
) {
    private val lock = Mutex()
    private var loaded = false
    private var policy: AndroidUpdatePolicy? = null
    private var dismissal: UpdateDismissal? = null
    private var busy = false
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    /** The current decision, for tests and the debug view. */
    suspend fun decision(): UpdateDecision = lock.withLock { loadLocked(); evaluateLocked() }

    /** The revision held, 0 when none. */
    suspend fun revision(): Long = lock.withLock { loadLocked(); policy?.revision ?: 0 }

    suspend fun open() = lock.withLock { loadLocked(); publishLocked() }

    /** One request. True when a newer valid policy was accepted. Never throws for the service's answer or the network. */
    suspend fun check(): Boolean {
        val response = try {
            http.send(HttpRequest("GET", url, emptyMap(), null))
        } catch (_: IOException) {
            null
        }
        return lock.withLock {
            loadLocked()
            val accepted = response != null && try { acceptLocked(response.status, response.body) } catch (_: IllegalArgumentException) { false }
            // Also re-evaluated when nothing new arrived: an expiry or a reminder may have fallen due.
            publishLocked()
            accepted
        }
    }

    /**
     * Checks now, then every [FALLBACK_MS] until canceled. The caller cancels it when the app leaves
     * the screen. A request that hangs (up to the transport's own timeouts) never delays a decision
     * that falls due meanwhile: an expired block is released on time, service reachable or not.
     */
    suspend fun whileOnScreen() = coroutineScope {
        launch { onSchedule() }
        while (true) {
            check()
            delay(FALLBACK_MS)
        }
    }

    /** Bumped whenever the held policy or the reminder changes, so [onSchedule] re-reads its times. */
    private val changed = MutableStateFlow(0L)

    /** Shows the decision now, then again at each of the held policy's own times, without the network. */
    private suspend fun onSchedule() {
        changed.collectLatest {
            while (true) {
                val wait = lock.withLock {
                    loadLocked()
                    publishLocked()
                    nextChangeInLocked()
                } ?: break
                delay(wait)
            }
        }
    }

    /** Milliseconds until the decision can next change by the clock alone, or null when it cannot. */
    private fun nextChangeInLocked(): Long? {
        val held = policy ?: return null
        val now = clock.now()
        val times = listOfNotNull(
            held.expiresAt + 1,
            held.issuedAt - UpdateRules.CLOCK_SKEW_MS,
            dismissal?.takeIf { it.revision == held.notice }?.until,
        )
        return times.filter { it > now }.minOrNull()?.let { it - now }
    }

    /** A recording started or ended: a notice that does not block waits for it. */
    suspend fun setBusy(value: Boolean) = lock.withLock {
        if (busy != value) {
            busy = value
            loadLocked()
            publishLocked()
        }
    }

    /** "Later": hides a dismissible notice until its reminder. A notice that cannot be dismissed stays. Returns whether it was. */
    suspend fun dismiss(): Boolean = lock.withLock {
        loadLocked()
        val held = policy ?: return@withLock false
        if (!evaluateLocked().dismissible) return@withLock false
        val next = UpdateDismissal(held.notice, clock.now() + held.remindAfterSeconds * 1000)
        try { save(held, next) } catch (_: IOException) { return@withLock false }
        dismissal = next
        changed.value++
        publishLocked()
        true
    }

    private fun evaluateLocked() = UpdateRules.evaluate(policy, client, clock.now(), dismissal, busy)

    private suspend fun publishLocked() = apply(evaluateLocked().action())

    private suspend fun acceptLocked(status: Int, body: ByteArray): Boolean {
        if (status != 200 || body.size > UpdateRules.MAX_BODY_BYTES) return false
        val next = UpdateRules.parse(String(body, Charsets.UTF_8))
        if (next.revision <= (policy?.revision ?: 0)) return false
        if (!UpdateRules.current(next, clock.now())) return false
        // Saved first: a policy that could not be kept is not adopted (`updates.js` `acceptOne`).
        try { save(next, dismissal) } catch (_: IOException) { return false }
        policy = next
        changed.value++
        return true
    }

    private suspend fun loadLocked() {
        if (loaded) return
        loaded = true
        val record = try {
            cache.load()?.let { json.decodeFromString(UpdateCacheRecord.serializer(), it) }
        } catch (_: IOException) {
            null
        } catch (_: SerializationException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        } ?: return
        // A record saved for another service address has no authority here.
        if (record.authority != url) return
        policy = record.policy?.let { try { UpdateRules.validate(it) } catch (_: IllegalArgumentException) { null } }
        dismissal = record.dismissal
    }

    private suspend fun save(p: AndroidUpdatePolicy, d: UpdateDismissal?) =
        cache.save(json.encodeToString(UpdateCacheRecord.serializer(), UpdateCacheRecord(url, p.record, d)))

    companion object {
        /** The spec's foreground fallback (README "60-second foreground fallback"; `updates.js` 60000). */
        const val FALLBACK_MS = 60_000L
    }
}
