@file:OptIn(kotlinx.serialization.ExperimentalSerializationApi::class)

package dev.richos.android.core

import dev.richos.android.core.protocol.Row
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant

@Serializable
data class Company(val id: String, val name: String)

@Serializable
data class ConversationThread(
    val id: String,
    val title: String,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val titled: Boolean = true,
    @EncodeDefault(EncodeDefault.Mode.NEVER) @SerialName("company_id") val companyId: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val company: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) @SerialName("last_at") val lastAt: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val state: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val pinned: Boolean = false,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val archived: Boolean = false,
    @EncodeDefault(EncodeDefault.Mode.NEVER) @SerialName("later_until") val laterUntil: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) @SerialName("last_words") val lastWords: String? = null,
) {
    internal val activeJob get() = state == "working" || state == "needs_you"
    val canReceiveShare get() = id.isNotBlank() && !id.startsWith("call:") && name.isNotBlank() &&
        (!local || companyId != null)
    val name get() = if (titled) title else "New chat"
    val local get() = id.startsWith(LOCAL)
    fun visible(now: Long) = !archived && (laterUntil?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() } ?: 0) <= now
}

internal const val LOCAL = "phone:"
private val order = compareByDescending<ConversationThread> { it.state == "needs_you" }
    .thenByDescending { it.pinned }.thenByDescending { it.lastAt }

@Serializable
data class Draft(val text: String = "", val files: List<Attachment> = emptyList(), val anchor: ReadingAnchor? = null)

@Serializable
data class Chats(
    val job: MacJob? = null,
    val answeredTitle: String? = null,
    val stopping: String? = null,
    val enabled: Boolean = false,
    val list: Boolean = false,
    val companies: List<Company> = emptyList(),
    // A missing mark means due. Keep the words readable until the whole page arrives.
    @EncodeDefault(EncodeDefault.Mode.NEVER) val loaded: Set<String> = emptySet(),
    val drafts: Map<String, Draft> = emptyMap(),
    // For queued messages and sheets still addressing a recently accepted draft.
    val destinations: Map<String, String> = emptyMap(),
    // Back from an empty New chat restores the previous selection, even across a restart.
    @EncodeDefault(EncodeDefault.Mode.NEVER) val beforeNewChat: String? = null,
)

@Serializable
internal data class ChatChanges(
    val companies: List<Company>? = null,
    val chats: List<ConversationThread> = emptyList(),
    val gone: List<String> = emptyList(),
    val threads: List<ConversationThread> = emptyList(),
)

@Serializable
internal data class Recent(@SerialName("thread_id") val thread: String, val messages: List<Row>, val more: Boolean)

val AppState.currentChat get() = threads.find { it.id == selectedThreadId }
val AppState.newChat get() = currentChat?.local == true && outbox.none { it.threadId == selectedThreadId }
val AppState.missingHistory get() = chats.enabled && !chats.list && currentChat?.local == false &&
    selectedThreadId !in chats.loaded && messages.isEmpty() && sent.isEmpty()

internal fun List<ConversationThread>.recentChats() = filter { !it.local && !it.archived && it.laterUntil == null }
    .sortedByDescending { it.lastAt }.take(20)

// Only the stream supplies the open chat. Only the 20 most recent chats are kept up to date.
internal fun Session.duePages(): Set<String> {
    if (!online || !paired || "chats" !in capabilities) return emptySet()
    return threads.recentChats().filter { it.id != selectedThreadId }
        .map { it.id }.toSet() - chats.loaded
}

internal fun Session.due(id: String) = if (id !in chats.loaded) this else copy(chats = chats.copy(loaded = chats.loaded - id))

internal fun Session.anchor(id: String) = if (id == selectedThreadId) readingAnchor else chats.drafts[id]?.anchor

internal fun ReadingAnchor.onRow(row: Row) = messageId == row.id || messageId.startsWith(row.id + "#")

internal fun Session.needsEarlierPage(id: String): Boolean {
    val place = anchor(id)?.takeUnless { it.phoneOnly } ?: return false
    val target = place.messageId
    // Job cards and their answers are drawn on the phone, never in a Mac page.
    if (target.startsWith("okay:") || target.startsWith("answer:") || target.startsWith("question:")) return false
    return olderAvailable[id] == true && cache[id].orEmpty().none(place::onRow)
}

// Only a page proves where older rows start. A live row's cursor counts across chats.
internal fun Session.historyCursor(id: String): Long? {
    val first = cache[id]?.firstOrNull() ?: return null
    return first.cursor.takeIf { (pagedRows[id] ?: 0) > 0 }
}

/** A trim can remove part or all of the paged prefix, on disk or when leaving a chat. */
fun Session.retainedPageRows(id: String, retained: Int): Int {
    val dropped = cache[id].orEmpty().size - retained
    return ((pagedRows[id] ?: 0) - dropped).coerceAtLeast(0)
}

internal fun Session.withPage(id: String, rows: List<Row>, more: Boolean, paged: Int) = copy(
    cache = cache + (id to rows), olderAvailable = olderAvailable + (id to more),
    pagedRows = pagedRows + (id to paged),
)

// Older builds did not mark page rows. Only recover a reading place when the saved
// positions run without a gap into the same row at the same position on the Mac.
private fun List<Row>.matchesPage(page: List<Row>, overlap: Int): Boolean {
    val start = page.first().cursor - overlap
    if (start < 1 || this[overlap].cursor != page.first().cursor) return false
    val seen = page.mapTo(mutableSetOf()) { it.id }
    return (0 until overlap).all { i ->
        val row = this[i]
        row.threadId == page.first().threadId && row.cursor == start + i && seen.add(row.id)
    }
}

internal fun Session.page(id: String, rows: List<Row>, more: Boolean, hello: Boolean = false): Session {
    if (rows.any { it.threadId != id }) return this
    // A team job can keep a chat working long after the words are finished.
    val complete = rows.all { it.complete }
    val held = cache[id].orEmpty()
    // A closed page cannot finish a growing answer. Keep the words already
    // seen in the open stream until its next hello, including while offline.
    val page = if (hello || complete) rows else rows.mapNotNull { row ->
        if (row.complete) row else held.find { it.id == row.id }?.copy(cursor = row.cursor)
    }
    // A saved reading place can keep the prefix before the first shared row.
    // Never sort a stream cursor against a position in a page.
    val shared = if (more && (anchor(id) != null || !complete)) held.indexOfFirst { it.id == rows.firstOrNull()?.id } else -1
    // A known zero means the window starts with a live row. Never infer a cursor for it.
    val prefix = pagedRows[id] ?: if (shared > 0 && held.matchesPage(rows, shared)) shared else 0
    val overlap = if (prefix > 0) shared else -1
    val window = if (overlap > 0) held.take(overlap) + page else page
    val earlier = if (overlap > 0) (held.first().cursor > 1) else more
    // If live rows lie between two pages, their hub IDs are still not history positions.
    return withPage(id, window, earlier, if (overlap > prefix) prefix else window.size).copy(
        chats = chats.copy(loaded = if (complete) chats.loaded + id else chats.loaded - id))
}

fun AppState.chatList(company: String?, search: String?, now: Long): List<ConversationThread> {
    val term = search?.trim().orEmpty()
    return threads.filter { chat ->
        if (term.isNotEmpty()) chat.name.contains(term, true)
        else chat.visible(now) && (company == null || chat.companyId == company)
    }.sortedWith(order)
}

internal fun Session.openThread(id: String?): Session {
    val old = selectedThreadId
    if (old == id) return copy(chats = chats.copy(list = false))
    val held = Draft(draft, pendingAttachments, readingAnchor)
    var drafts = chats.drafts
    if (old != null) drafts = if (held == Draft()) drafts - old else drafts + (old to held)
    val leaving = if (old != null && cache[old].orEmpty().any { !it.complete }) due(old) else this
    val entering = drafts[id] ?: Draft()
    val rows = cache[old].orEmpty()
    val trim = old != null && readingAnchor == null && rows.size > Session.CACHE_ROWS
    return copy(
        cache = if (trim) cache + (old to rows.takeLast(Session.CACHE_ROWS)) else cache,
        pagedRows = if (trim) pagedRows + (old to retainedPageRows(old, Session.CACHE_ROWS)) else pagedRows,
        olderAvailable = if (trim) olderAvailable + (old to true) else olderAvailable,
        streamCursor = if ("chats" in capabilities) null else streamCursor,
        selectedThreadId = id, draft = entering.text, pendingAttachments = entering.files, readingAnchor = entering.anchor,
        chats = leaving.chats.copy(list = false, drafts = if (id == null) drafts else drafts - id,
            beforeNewChat = old.takeIf { id?.startsWith(LOCAL) == true }),
    )
}

internal fun Session.updateChats(change: ChatChanges, replace: Boolean): Session {
    val incoming = change.chats.associateBy { it.id }
    val gone = if (replace) threads.filter { !it.local && it.id !in incoming }.map { it.id }.toSet() else change.gone.toSet()
    val previous = threads.associateBy { it.id }
    val loaded = chats.loaded.filterTo(mutableSetOf()) { id ->
        id !in gone && id in cache && (!replace && id == selectedThreadId ||
            incoming[id]?.lastAt.orEmpty() <= previous[id]?.lastAt.orEmpty() &&
                !(id in incoming && previous[id]?.activeJob == true && incoming[id]?.activeJob != true) &&
                cache[id].orEmpty().all { it.complete })
    }
    val entries = threads.filter { it.id !in gone && it.id !in incoming } + incoming.values
    val removed = selectedThreadId in gone
    val base = if (removed) openThread(null) else this
    return base.copy(
        threads = entries.sortedWith(order),
        chats = base.chats.copy(enabled = true, list = removed || chats.list, companies = change.companies ?: chats.companies,
            loaded = loaded, drafts = base.chats.drafts - gone),
        cache = cache - gone, olderAvailable = olderAvailable - gone, pagedRows = pagedRows - gone,
        sent = sent.filterNot { it.threadId in gone }, echoes = echoes.filterNot { it.threadId in gone },
    )
}

internal fun Session.created(local: String, id: String, at: String): Session {
    val old = threads.find { it.id == local } ?: return this
    val named = threads.filterNot { it.id == local }
    val rows = if (named.any { it.id == id }) named else named + old.copy(id = id, lastAt = at, state = "working")
    val draft = chats.drafts[local]
    return copy(
        selectedThreadId = if (selectedThreadId == local) id else selectedThreadId,
        streamCursor = if (selectedThreadId == local) null else streamCursor,
        keptRecordings = keptRecordings.map { if (it.threadId == local) it.copy(threadId = id) else it },
        activeRecording = activeRecording?.let { if (it.threadId == local) it.copy(threadId = id) else it },
        threads = rows, chats = chats.copy(
            drafts = if (draft == null) chats.drafts else chats.drafts - local + (id to draft),
            destinations = chats.destinations + (local to id),
        ),
    )
}

/** The first message names only the company. Later ones wait for the Mac's id, even across a restart. */
internal fun OutboxItem.address(thread: String, company: String? = null): OutboxItem = copy(
    threadId = thread, startCompany = company,
    wire = when (kind) {
        "voice" -> Wire.voicePath(clientId, thread, seconds!!, queuedAt, company)
        "attachments" -> Wire.attachments(clientId, thread, text, attachments.orEmpty(), queuedAt, company)
        else -> if (company != null) Wire.newChat(clientId, company, text, queuedAt) else Wire.text(clientId, thread, text, queuedAt)
    },
)
