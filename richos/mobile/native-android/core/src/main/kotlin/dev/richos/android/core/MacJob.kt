package dev.richos.android.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

@Serializable
data class Limits(val min: Int, val max: Int)

@Serializable
data class Choice(
    val id: String, val label: String, val covers: String? = null,
    val length: Int? = null, val unit: String? = null, val minutes: Limits? = null, val hours: Limits? = null,
) {
    fun range(unit: String?) = when (unit) {
        "minutes" -> minutes
        "hours" -> hours
        else -> null
    }
}

@Serializable
data class Okay(
    val id: String, val kind: String, val title: String, val rows: List<List<String>>,
    val foot: String, val choices: List<Choice>, val preview: Boolean = false,
) {
    fun accepts(press: Action.AnswerOkay): Boolean {
        val choice = choices.find { it.id == press.answer } ?: return false
        if (press.id != id || press.answer !in listOf("once", "time", "always", "yes", "cancel")) return false
        if (press.answer != "time") return press.unit == null && press.length == null
        val limit = choice.range(press.unit) ?: return false
        return press.length != null && press.length in limit.min..limit.max
    }
}

@Serializable
data class Answered(@SerialName("okay_id") val id: String, val answer: String, val by: String, val at: String)

@Serializable
data class MacJob(
    val id: String, @SerialName("thread_id") val threadId: String, val company: String? = null,
    val state: String, val question: String? = null, val okay: Okay? = null, val answered: Answered? = null,
    @SerialName("changed_at") val changedAt: String,
) {
    val ended get() = state == "stopped" || state == "done"

    fun press(client: String, action: Action, at: String): OutboxItem {
        val answer = action as? Action.AnswerOkay
        val kind = if (answer == null) "job_stop" else "okay"
        if (ended || (answer != null && okay?.accepts(answer) != true) || (action is Action.StopJob && action.id != id)) {
            throw CoreError("This job has changed on your Mac.")
        }
        val body = buildJsonObject {
            put("client_id", client)
            put("thread_id", threadId)
            put("kind", kind)
            if (answer == null) put("job_id", id) else {
                put("okay_id", answer.id)
                put("answer", answer.answer)
                answer.length?.let { put("length", it) }
                answer.unit?.let { put("unit", it) }
            }
        }
        return OutboxItem(client, threadId, kind, "", queuedAt = at, wire = body.toString(), jobId = id, okayId = answer?.id)
    }
}

@Serializable
internal data class JobFrame(val job: MacJob? = null, val answered: Answered? = null, val stopped: Boolean? = null)

val AppState.chatJob get() = chats.job?.takeIf { "jobs" in capabilities && it.threadId == selectedThreadId && !chats.list }
val AppState.stopping get() = chatJob?.let { job ->
    !job.ended && (chats.stopping == job.id || outbox.any { it.kind == "job_stop" && it.jobId == job.id })
} == true

internal fun Session.withJob(job: MacJob?): Session {
    val stopping = chats.stopping?.takeIf { it == job?.id && !job.ended }
    val title = job?.answered?.let { answer ->
        when (answer.id) {
            chats.job?.okay?.id -> chats.job?.okay?.title
            chats.job?.answered?.id -> chats.answeredTitle
            else -> null
        }
    }
    return copy(chats = chats.copy(job = job, stopping = stopping, answeredTitle = title))
}

data class JobLine(val title: String, val detail: String? = null, val stop: Boolean = true, val show: Boolean = false, val live: Boolean = false)

fun AppState.jobLine(inView: Boolean): JobLine? {
    val job = chatJob ?: return null
    if (job.state == "stopped") return JobLine("Stopped. Your Mac is yours again.", stop = false)
    if (job.state == "done") {
        val report = messages.any { it.role == "rich" && it.complete && it.createdAt.orEmpty() >= job.changedAt }
        return if (report) null else JobLine("Done on your Mac", stop = false)
    }
    if (stopping) return if (online) JobLine("Stopping…", stop = false)
        else JobLine("Stop has not reached your Mac yet", "This phone keeps trying. If you are near the Mac, press Stop there.", stop = false)
    if (job.okay != null && inView) return null
    if (!online) return JobLine("No word from your Mac", "Rich was working when the connection dropped.")
    if (job.okay != null) return JobLine("Rich needs your okay", show = true)
    return when (job.state) {
        "starting" -> JobLine("Starting on your Mac…")
        "paused" -> JobLine("Rich paused", "Someone is using your Mac. He goes on when they press Continue.")
        "question" -> JobLine("Rich needs your answer", show = !inView)
        "working" -> JobLine("Rich is working on your Mac", live = true)
        else -> null
    }
}
