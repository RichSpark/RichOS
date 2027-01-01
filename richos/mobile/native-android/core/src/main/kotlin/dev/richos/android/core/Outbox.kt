package dev.richos.android.core

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.math.max
import kotlin.math.min

/**
 * The durable outbox: a port of the preserved phone queue, `richos/web/web-app/lib/queue.js`,
 * rule for rule, so every client retries the same way (build plan §3.3; adoption ledger §2.8
 * C5, whose rules `queue.js` already carries):
 *
 *  1. Durable BEFORE it resolves: [enqueue] writes to storage first.
 *  2. A message's `clientId` is fixed at enqueue, so a retry is idempotent on the Mac.
 *  3. Anything left `sending` by a launch that died mid-flight becomes `waiting` again, marked
 *     `resumedAfterInterruptedSend`, due at once ([load]).
 *  4. Oldest first, stopping at the first one that cannot go. Only a transport failure stays
 *     queued (`waiting`, with a back-off); a final answer is `blocked` and waits for the user.
 *     The one exception: hidden, inside a batch's bound after Home, a temporary failure waits out
 *     its own back-off and goes again under the same `clientId`, within the bound's requests and
 *     bytes (the iPhone re-walk's D3), because off screen nothing else would try it.
 *  5. No timer lives here: [dueInMs] says when something is owed a try, and the app owns ONE timer.
 *
 * Back-off: 1 s, doubling, capped at 16 s ([retryDelayMs]). A write-revision per message stops a
 * slow send from resurrecting a message the user discarded meanwhile (T3's outbox revision).
 */
class Outbox(private val storage: OutboxStorage, private val clock: Clock) {
    private var items: List<OutboxItem> = emptyList()
    private val revisions = HashMap<String, Int>()
    private val flushLock = Mutex()
    private var flushing: CompletableDeferred<SendReport>? = null

    private val visible = MutableStateFlow(true)
    fun foregrounded() { visible.value = true }
    fun backgrounded() { visible.value = false }

    /** A reservation is durable before requests start; refund only if no work crossed background. */
    class CompletionLease(val allowed: Boolean, val finish: suspend (used: Boolean) -> Unit = {})

    private fun bump(clientId: String) {
        revisions[clientId] = (revisions[clientId] ?: 0) + 1
    }

    private fun revisionOf(clientId: String) = revisions[clientId] ?: 0

    /** Writes [item] only if nobody else touched it since [expected], and only while it is still queued. */
    private suspend fun write(item: OutboxItem, expected: Int?): Boolean {
        if (expected != null && revisionOf(item.clientId) != expected) return false
        if (items.none { it.clientId == item.clientId }) return false
        storage.put(item)
        items = items.map { if (it.clientId == item.clientId) item else it }
        bump(item.clientId)
        return true
    }

    /** Reads the queue back off the phone (rule 3). Returns how many were resumed. */
    suspend fun load(): Int {
        items = storage.all()
        var resumed = 0
        items = items.map { item ->
            if (item.state == OutboxState.SENDING) {
                val back = item.copy(state = OutboxState.WAITING, resumedAfterInterruptedSend = true, notBefore = 0)
                storage.put(back)
                bump(item.clientId)
                resumed++
                back
            } else {
                item
            }
        }
        return resumed
    }

    /** Ordered by when the user pressed send — the only order that means anything on the phone. */
    fun all(): List<OutboxItem> = items.sortedWith(compareByDescending<OutboxItem> { it.kind == "job_stop" }.thenBy { it.queuedAt }.thenByDescending { it.startCompany != null })

    fun isEmpty(): Boolean = items.isEmpty()

    suspend fun enqueue(item: OutboxItem): OutboxItem {
        items.firstOrNull { it.clientId == item.clientId }?.let { return it }
        storage.put(item)
        bump(item.clientId)
        items = items + item
        return item
    }

    /**
     * Milliseconds until something is owed a try; 0 = now; null = nothing waiting. Blocked items wait
     * for the user, not a clock; [held] items wait for the update policy that holds them.
     */
    fun dueInMs(held: (OutboxItem) -> Boolean = { false }): Long? {
        val at = clock.now()
        return items.filter { it.state != OutboxState.BLOCKED && !held(it) }
            .minOfOrNull { max(0L, (it.notBefore ?: 0L) - at) }
    }

    /** Try to hand the queue to the Mac. Concurrent calls collapse into the one in flight. */
    suspend fun flush(
        lease: suspend () -> CompletionLease = { CompletionLease(false) },
        held: (OutboxItem) -> Boolean = { false },
        send: suspend (OutboxItem) -> Receipt,
    ): SendReport {
        val (mine, owner) = flushLock.withLock {
            flushing?.let { it to false } ?: CompletableDeferred<SendReport>().also { flushing = it }.let { it to true }
        }
        if (!owner) return mine.await()
        var reserved: CompletionLease? = null
        var used = false
        try {
            reserved = if (all().any {
                it.state == OutboxState.WAITING && (it.notBefore ?: 0L) <= clock.now() &&
                    it.kind != "answer" && it.kind != "question_seen" && !held(it)
            }) lease()
                else CompletionLease(false)
            val report = supervisorScope {
                var backgroundRequests = 0
                var backgroundBytes = 0
                var expired = false
                var boundEndsAt: Long? = null
                var inFlight: Job? = null
                var current: OutboxItem? = null
                val deadline = launch(start = CoroutineStart.UNDISPATCHED) {
                    visible.first { !it }
                    used = true
                    val item = current
                    if (item != null) {
                        backgroundRequests++
                        backgroundBytes += completionBytes(item)
                    }
                    if (reserved.allowed && backgroundBytes <= COMPLETION_BYTES) {
                        boundEndsAt = clock.now() + COMPLETION_MS
                        delay(COMPLETION_MS)
                    }
                    expired = true
                    visible.first { !it }
                    inFlight?.cancel(CancellationException("background completion budget"))
                }
                try {
                    fun admit(item: OutboxItem): Boolean =
                        if (visible.value) true
                        else if (item.jobId != null) false
                        else if (!reserved.allowed || expired || backgroundRequests >= COMPLETION_MESSAGES ||
                            completionBytes(item) > COMPLETION_BYTES - backgroundBytes) false
                        else {
                            used = true
                            backgroundRequests++
                            backgroundBytes += completionBytes(item)
                            true
                        }
                    /**
                     * Whether [failed] goes again in this batch while the app is hidden (the iPhone
                     * re-walk's D3, on Android): off screen nothing else would try it, because the
                     * connection owner has closed the stream, so neither the app's timer nor a
                     * reopened link drains the outbox. It goes only after a temporary failure at the
                     * Mac or the network (never the phone's own deferral), when the outbox's own
                     * pause ([OutboxItem.notBefore], 1 s doubling) ends before the bound already
                     * started does, and the batch has a request and the bytes left for it; [admit]
                     * still counts the new request. The pause is the request slot, so the bound
                     * running out cancels it.
                     */
                    suspend fun goesAgain(failed: OutboxItem, failure: TransportFailure): Boolean {
                        if (visible.value || failure.reason in DEFERRALS) return false
                        if (failed.jobId != null || failed.kind == "answer" || failed.kind == "question_seen") return false
                        // The bound is opened by [deadline] on the hiding it is about to be handed;
                        // let it run once rather than read a bound that has not been set yet. If it
                        // still has not, the message waits as before: never a retry without a bound.
                        if (boundEndsAt == null) yield()
                        val endsAt = boundEndsAt ?: return false
                        if (!reserved.allowed || expired || backgroundRequests >= COMPLETION_MESSAGES ||
                            completionBytes(failed) > COMPLETION_BYTES - backgroundBytes) return false
                        val now = clock.now()
                        val pause = max(0L, (failed.notBefore ?: now) - now)
                        if (now + pause >= endsAt) return false
                        val wait = async { delay(pause) }
                        inFlight = wait
                        return try {
                            wait.await()
                            true
                        } catch (stopped: CancellationException) {
                            currentCoroutineContext().ensureActive()
                            false
                        } finally { inFlight = null }
                    }
                    drain(held, again = { failed, failure -> goesAgain(failed, failure) }) { item ->
                        // Storage may suspend across backgrounding or the deadline. Admission
                        // belongs immediately before transport, after the durable sending write.
                        val request = async(start = CoroutineStart.UNDISPATCHED) {
                            if (!admit(item)) throw CompletionDeferred()
                            current = item
                            send(item)
                        }
                        inFlight = request
                        // A request hung by a dropped network never faults inside the bound (the
                        // transport's own read timeout is 30 s). Hidden, inside a bound that has
                        // started, it gets its own deadline: cut, then [goesAgain] decides.
                        var cutByDeadline = false
                        val cutter = launch(start = CoroutineStart.UNDISPATCHED) {
                            visible.first { !it }
                            if (boundEndsAt == null) yield()
                            val endsAt = boundEndsAt ?: return@launch
                            // With less than a full deadline left, the bound's own end cuts it.
                            if (endsAt - clock.now() <= HIDDEN_ATTEMPT_MS) return@launch
                            delay(HIDDEN_ATTEMPT_MS)
                            cutByDeadline = true
                            request.cancel(CancellationException("hidden attempt deadline"))
                        }
                        try { request.await() }
                        catch (stopped: CancellationException) {
                            currentCoroutineContext().ensureActive()
                            throw TransportFailure(if (cutByDeadline) "timeout" else "background-budget", retryable = true)
                        } finally { cutter.cancel(); current = null; inFlight = null }
                    }
                } finally { deadline.cancel() }
            }
            mine.complete(report)
            return report
        } catch (e: Throwable) {
            mine.completeExceptionally(e)
            throw e
        } finally {
            withContext(NonCancellable) {
                try { reserved?.finish?.invoke(used || !visible.value) }
                finally { flushLock.withLock { flushing = null } }
            }
        }
    }

    private class CompletionDeferred : Exception()

    /**
     * [again] answers a temporary failure: true once the failed message's own pause has been waited
     * out and it should go again now, under the same `clientId`, in this same pass.
     */
    private suspend fun drain(
        held: (OutboxItem) -> Boolean,
        again: suspend (OutboxItem, TransportFailure) -> Boolean = { _, _ -> false },
        send: suspend (OutboxItem) -> Receipt,
    ): SendReport {
        var report = SendReport()
        val at = clock.now()
        val visited = HashSet<String>()
        var owed: String? = null
        while (true) {
            // A person can submit more messages while the first request is awaiting the Mac.
            // Include those intents in this same batch, subject to its existing background budget.
            val queued = all().firstOrNull { it.clientId !in visited } ?: break
            visited += queued.clientId
            if (queued.state == OutboxState.BLOCKED) {
                report = report.copy(blocked = report.blocked + 1)
                continue
            }
            // The hosted update policy holds it (a required update, or its kind switched off): it
            // stays as it is, untried, and nothing behind it goes first, so the order holds.
            if (held(queued)) {
                val waiting = items.count { it.state == OutboxState.WAITING }
                return report.copy(waiting = waiting, reason = HELD_BY_POLICY)
            }
            // The message whose pause [again] has just waited out is due, whatever `at` says.
            val waitedOut = queued.clientId == owed
            owed = null
            if (!waitedOut && (queued.notBefore ?: 0L) > at) {
                val waiting = items.count { it.state == OutboxState.WAITING }
                return report.copy(deferred = waiting, waiting = waiting, reason = queued.lastReason)
            }
            val sending = queued.copy(state = OutboxState.SENDING, attempts = queued.attempts + 1)
            if (!write(sending, revisionOf(queued.clientId))) continue
            val mine = revisionOf(queued.clientId)
            try {
                val receipt = send(sending)
                if (receipt.duplicate) report = report.copy(duplicates = report.duplicates + 1)
                if (revisionOf(sending.clientId) != mine) continue
                storage.remove(sending.clientId)
                items = items.filter { it.clientId != sending.clientId }
                bump(sending.clientId)
                report = report.copy(sent = report.sent + 1)
            } catch (_: CompletionDeferred) {
                // No request started. Preserve its original attempt count and due time.
                write(queued, mine)
                return report.copy(waiting = items.count { it.state == OutboxState.WAITING })
            } catch (e: CancellationException) {
                // Closing a socket/owner must never strand a live process with a SENDING item.
                withContext(NonCancellable) {
                    write(sending.copy(state = OutboxState.WAITING, notBefore = 0), mine)
                }
                throw e
            } catch (e: TransportFailure) {
                val failed = sending.copy(
                    state = if (e.retryable) OutboxState.WAITING else OutboxState.BLOCKED,
                    lastReason = e.reason,
                    notBefore = clock.now() + retryDelayMs(sending.attempts),
                )
                if (!write(failed, mine)) continue
                if (e.retryable) {
                    // Durable as waiting first: if the process ends during the pause, the message
                    // is on disk as it was before this change, owed a try on the next launch.
                    if (again(failed, e)) {
                        visited -= failed.clientId
                        owed = failed.clientId
                        continue
                    }
                    return report.copy(waiting = items.count { it.state == OutboxState.WAITING }, reason = e.reason)
                }
                report = report.copy(blocked = report.blocked + 1, reason = report.reason ?: e.reason)
                if (e.aboutThisMessage) continue
                return report
            }
        }
        return report.copy(waiting = items.count { it.state == OutboxState.WAITING })
    }

    /** A local edit is safe only before any transport attempt, with no drain running. */
    suspend fun replaceUnsent(item: OutboxItem): Boolean = flushLock.withLock {
        if (flushing != null) return@withLock false
        val previous = items.firstOrNull { it.clientId == item.clientId } ?: return@withLock false
        if (previous.state != OutboxState.WAITING || previous.attempts != 0) return@withLock false
        storage.put(item)
        items = items.map { if (it.clientId == item.clientId) item else it }
        bump(item.clientId)
        true
    }

    suspend fun discard(clientId: String) {
        bump(clientId)
        storage.remove(clientId)
        items = items.filter { it.clientId != clientId }
    }

    /** The user's "Try now": blocked items go back to waiting and every clock is cleared. */
    fun retryEverythingNow() {
        items = items.map { it.copy(state = if (it.state == OutboxState.BLOCKED) OutboxState.WAITING else it.state, notBefore = 0) }
    }

    /**
     * The stream to the Mac has just opened (a return to the screen always reopens it, since the
     * stream is closed in the background; a drop and reconnect while on screen reopens it too): the
     * link is new evidence, so every waiting message is owed a try NOW, the way "Try now" clears
     * the clocks. Without this, a message that failed 10 s before the return sat out the rest of its
     * back-off (up to 16 s) on a link that had just proved itself.
     *
     * Two differences from [retryEverythingNow], both deliberate: a BLOCKED message stays blocked (a
     * final answer, a refusal or a conflict, waits for the person and is never resent by a return),
     * and the attempt count is kept, so a message that fails again resumes its back-off where it
     * was. While the stream stays open and the Mac keeps failing, nothing here runs and the back-off
     * holds. In memory only, as "Try now" is: the next opening clears the clocks again.
     */
    fun dueNow() {
        items = items.map { if (it.state == OutboxState.WAITING && (it.notBefore ?: 0L) > 0L) it.copy(notBefore = 0) else it }
    }

    suspend fun clear() {
        for (item in items) {
            bump(item.clientId)
            storage.remove(item.clientId)
        }
        items = emptyList()
    }

    companion object {
        const val COMPLETION_MS = 5_000L
        const val COMPLETION_MESSAGES = 3
        /** Hidden, one request may hang this long before it is cut and goes again (inside the 5 s bound). */
        const val HIDDEN_ATTEMPT_MS = 2_000L
        const val COMPLETION_BYTES = 256 * 1024
        /** A drain stopped at a message the hosted update policy holds (core `heldByPolicy`). */
        const val HELD_BY_POLICY = "update-policy"

        /** The phone's own deferrals, never a fault at the Mac: hidden, nothing answers them again. */
        private val DEFERRALS = setOf("background", "background-budget")
        // Media requires a separately costed transfer policy. Never guess its remaining size.
        private fun completionBytes(item: OutboxItem): Int =
            if (item.kind == "text") (item.wire ?: item.text).toByteArray(Charsets.UTF_8).size + 4096
            else COMPLETION_BYTES + 1

        const val FIRST_RETRY_MS = 1_000L
        const val MAX_RETRY_MS = 16_000L

        fun retryDelayMs(attempt: Int): Long = min(FIRST_RETRY_MS shl max(0, attempt - 1).coerceAtMost(20), MAX_RETRY_MS)
    }
}
