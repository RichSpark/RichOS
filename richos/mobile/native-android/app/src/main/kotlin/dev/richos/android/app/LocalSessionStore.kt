package dev.richos.android.app

import dev.richos.android.core.Clock
import dev.richos.android.core.Session
import dev.richos.android.core.SessionStore
import dev.richos.android.core.SavedHistory
import dev.richos.android.core.retainedPageRows
import java.io.File
import java.io.IOException

/** Small user work is durable on every action; reconstructable history has a separate bounded file. */
class LocalSessionStore(dir: File, private val clock: Clock = Clock { System.currentTimeMillis() }) : SessionStore {
    private val user = JsonFile(File(dir, "session.json"), Session.serializer()) { Session() }
    private val history = JsonFile(File(dir, "history.json"), SavedHistory.serializer()) { SavedHistory() }
    private var lastUser: Session? = null
    private var lastHistory: SavedHistory? = null
    private var lastHistoryAt: Long? = null
    private var historyUnreadable = false

    override suspend fun read(): Session {
        val original = user.read()
        lastUser = original
        // Upgrades already have a chat list on disk. Make it reachable on an offline first launch.
        val saved = if (!original.paired || original.chats.enabled) original else original.copy(
            chats = original.chats.copy(enabled = true, list = original.selectedThreadId == null),
        )
        val cached = try { history.read() } catch (_: IOException) { historyUnreadable = true; null }
        lastHistory = cached
        // A legacy session carries its own history and cursor until its first successful new write.
        if (saved.cache.isNotEmpty() || cached?.identity != identity(saved)) return saved.copy(online = false)
        // A tail replay need not include a page. Get one on the first connection after upgrading.
        return saved.copy(cache = cached.rows, olderAvailable = cached.older, pagedRows = cached.pagedRows.orEmpty(),
            streamCursor = cached.cursor.takeIf { cached.pagedRows != null }, online = false)
    }

    override suspend fun write(session: Session) {
        val metadata = session.copy(cache = emptyMap(), olderAvailable = emptyMap(), pagedRows = emptyMap(), streamCursor = null)
        val userIntentChanged = metadata.pendingEnqueues != lastUser?.pendingEnqueues
        val anchorChanged = metadata.readingAnchor != lastUser?.readingAnchor
        if (metadata != lastUser) {
            user.write(metadata) // A failure here is a real user-work failure: propagate it.
            lastUser = metadata
        }
        val rows = session.cache.mapValues { (thread, rows) ->
            val anchor = if (thread == session.selectedThreadId) session.readingAnchor?.messageId else session.chats.drafts[thread]?.anchor?.messageId
            val index = anchor?.let { id -> rows.indexOfFirst { it.id == id }.takeIf { it >= 0 } }
            val count = if (index == null) Session.CACHE_ROWS else maxOf(Session.CACHE_ROWS, rows.size - index + 20).coerceAtMost(READING_CACHE_ROWS)
            rows.takeLast(count)
        }
        val trimmed = session.cache.filter { (thread, original) -> original.size > rows[thread].orEmpty().size }
        // The disk window might now start at a live hub ID. On restart ask the
        // stream for a page before using its first row for history.
        val resume = session.streamCursor.takeUnless { "chats" in session.capabilities && session.selectedThreadId in trimmed }
        val paged = session.pagedRows + trimmed.mapValues { (id, _) -> session.retainedPageRows(id, rows.getValue(id).size) }
        val cache = SavedHistory(identity(session), rows, session.olderAvailable + trimmed.mapValues { true }, resume, paged)
        val now = clock.now()
        // Only a reply's words arriving are coalesced. Whatever ends a burst is written at once,
        // because nothing comes back later for a skipped write: this store has no timer, by design
        // (Battery-check, CEO ruling 81). So a reply starting or finishing is due (D02: a replayed
        // reply's completion landed inside the window, and the cache kept it mid-stream until the
        // next process restored it cut off), and so is every write with no stream open: the link
        // lost, or core's `backgrounded`, the lifecycle's last write before the process may go.
        fun due() = anchorChanged || userIntentChanged || !session.online || lastHistoryAt == null ||
            now - lastHistoryAt!! >= CACHE_WRITE_MS || cache.identity != lastHistory?.identity ||
            cache.rows.mapValues { it.value.lastOrNull()?.id } != lastHistory?.rows?.mapValues { it.value.lastOrNull()?.id } ||
            arriving(cache) != arriving(lastHistory)
        if (!historyUnreadable && cache != lastHistory && due()) {
            try {
                history.write(cache)
                lastHistory = cache
                lastHistoryAt = now
            } catch (_: IOException) {
                // User work has already committed. Never report Send as failed after that point.
                // Stop repeated cache I/O failures for this process; remote history is recoverable.
                historyUnreadable = true
            }
        }
    }

    private fun identity(session: Session) = listOf(session.pairing.apiBase, session.pairing.deviceId).joinToString("\n")

    /** The rows still arriving, per conversation: a reply that has not reached its final state. */
    private fun arriving(history: SavedHistory?) = history?.rows?.mapValues { (_, rows) -> rows.filter { !it.complete }.map { it.id } }?.filterValues { it.isNotEmpty() }.orEmpty()

    companion object {
        const val CACHE_WRITE_MS = 250L
        const val READING_CACHE_ROWS = 10_000
    }
}
