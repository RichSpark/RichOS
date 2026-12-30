package dev.richos.android.ui.conversation

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.richos.android.core.*
import dev.richos.android.design.*
import dev.richos.android.ui.UiEvent
import dev.richos.android.ui.attach.SmallPicture
import dev.richos.android.ui.model.TimeLabels

@Composable
private fun edge() = if (Rich.colors.isDark) Rich.colors.ink.copy(alpha = .46f) else Rich.colors.line

@Composable
private fun Control(label: String, modifier: Modifier = Modifier, primary: Boolean = false, click: () -> Unit) {
    val c = Rich.colors
    Box(modifier.heightIn(min = 48.dp).widthIn(min = 48.dp)
        .then(if (primary) Modifier.background(c.signal, CircleShape) else Modifier.border(1.dp, edge(), CircleShape))
        .clickable(role = Role.Button, onClick = click).padding(horizontal = 14.dp), contentAlignment = Alignment.Center) {
        BasicText(label, style = Rich.type.readStrong.copy(color = if (primary) c.onSignal else c.ink, textAlign = TextAlign.Center))
    }
}

@Composable
internal fun MacLine(app: AppState, inView: Boolean, show: () -> Unit, emit: (UiEvent) -> Unit) {
    val job = app.chatJob ?: return
    val line = app.jobLine(inView) ?: return
    var hidden by remember(job.id, job.state) { mutableStateOf(false) }
    if (hidden) return
    if (job.state == "stopped") LaunchedEffect(job.id) {
        kotlinx.coroutines.delay(4000)
        hidden = true
    }
    val c = Rich.colors
    val t = Rich.type
    val large = LocalDensity.current.fontScale > 1.15f
    val button = @Composable {
        if (line.show) Control("Show", click = show)
        else if (line.stop) Control("Stop") { emit(UiEvent.Chat(Action.StopJob(job.id))) }
    }
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).plane(RoundedCornerShape(18.dp))
        .heightIn(min = 60.dp).padding(start = 14.dp, end = 7.dp, top = 7.dp, bottom = 7.dp)
        .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        verticalArrangement = Arrangement.Center) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (line.live) PulseDot(c.signal, 10.dp, 8.dp)
                    else RichIcon(when {
                        job.ended -> RichIcons.Check
                        app.stopping -> RichIcons.Spinner
                        !app.online -> RichIcons.Alert
                        job.state == "starting" -> RichIcons.Spinner
                        job.state == "paused" -> RichIcons.Pause
                        else -> RichIcons.Ask
                    }, chatGold(), 20.dp, Modifier.padding(end = 8.dp))
                    BasicText(line.title, style = t.readStrong.copy(color = c.ink, lineHeight = 21.sp))
                }
                line.detail?.let { BasicText(it, style = t.read.copy(color = c.inkSoft, lineHeight = 22.sp)) }
            }
            if (!large) button()
        }
        if (large) Box(Modifier.align(Alignment.End)) { button() }
    }
}

@Composable
internal fun OkayCard(card: Okay, picture: String?, pending: Boolean, emit: (UiEvent) -> Unit) {
    val c = Rich.colors
    val t = Rich.type
    val timed = card.choices.find { it.id == "time" }
    var number by rememberSaveable(card.id) { mutableStateOf((timed?.length ?: 2).toString()) }
    var unit by rememberSaveable(card.id) { mutableStateOf(timed?.unit ?: "hours") }
    var editing by rememberSaveable(card.id) { mutableStateOf(false) }
    val amount = number.toIntOrNull()
    val valid = timed?.range(unit)?.let { amount != null && amount in it.min..it.max } == true
    fun answer(choice: Choice) {
        val timedChoice = choice.id == "time"
        emit(UiEvent.Chat(Action.AnswerOkay(card.id, choice.id, amount.takeIf { timedChoice }, unit.takeIf { timedChoice })))
    }
    QuestionSurface {
        BasicText(card.title, style = t.answer.copy(fontFamily = RichFonts.Newsreader, fontSize = 22.sp, lineHeight = 28.sp, color = c.ink))
        if (card.preview && picture != null) SmallPicture(picture, "Your Mac’s screen")
        card.rows.forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                BasicText(row.firstOrNull().orEmpty(), Modifier.widthIn(max = 100.dp).weight(.34f), style = t.read.copy(color = c.inkSoft))
                BasicText(row.drop(1).joinToString("\n"), Modifier.weight(.66f), style = t.read.copy(color = c.ink))
            }
        }
        if (pending) {
            BasicText("Waiting for your Mac…", style = t.read.copy(color = c.inkSoft))
        } else if (timed == null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                card.choices.forEach { choice ->
                    Control(choice.label, primary = choice.id != "cancel") { answer(choice) }
                }
            }
        } else {
            for (choice in card.choices) {
                if (choice.id == "cancel") {
                    Control(choice.label, Modifier) { answer(choice) }
                    continue
                }
                val once = choice.id == "once"
                val time = choice.id == "time"
                val shape = RoundedCornerShape(10.dp)
                Row(Modifier.fillMaxWidth().background(if (once) c.signal else c.surface, shape)
                    .border(1.dp, if (once) c.signal else edge(), shape), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).heightIn(min = 48.dp).clickable(enabled = !time || valid, role = Role.Button) { answer(choice) }
                        .padding(horizontal = 14.dp, vertical = 10.dp)) {
                        val length = (number.ifEmpty { "__" }) + " " + if (amount == 1) unit.removeSuffix("s") else unit
                        val label = if (time) "Allow all for the next $length" else choice.label
                        val covers = when {
                            !time -> choice.covers
                            !valid -> timed.range(unit)?.let { "Enter a number from ${it.min} to ${it.max}." }
                            else -> {
                                val until = System.currentTimeMillis() + (amount ?: 0) * if (unit == "hours") 3600000L else 60000L
                                "Every job until " + TimeLabels.row(isoMillis(until), null)
                            }
                        }
                        BasicText(label, style = t.readStrong.copy(color = if (once) c.onSignal else c.ink))
                        if (covers != null) BasicText(covers, style = t.read.copy(color = if (once) c.onSignal else c.inkSoft))
                    }
                    if (time) Box(Modifier.size(48.dp).semantics { contentDescription = "Change the time" }
                        .clickable(role = Role.Button) { editing = !editing }, contentAlignment = Alignment.Center) {
                        RichIcon(RichIcons.ChevronRight, c.ink, 22.dp, Modifier.rotate(if (editing) -90f else 90f))
                    }
                }
                if (time && editing) {
                    val limits = timed.range(unit) ?: continue
                    fun step(delta: Int) {
                        number = ((amount ?: 0) + delta).coerceIn(limits.min, limits.max).toString()
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                        Control("−", Modifier.semantics { contentDescription = "Less" }) { step(-1) }
                        BasicTextField(
                            value = number,
                            onValueChange = { if (it.length <= 2 && it.all(Char::isDigit)) number = it },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            cursorBrush = SolidColor(c.ink),
                            textStyle = t.bodyStrong.copy(color = c.ink, textAlign = TextAlign.Center),
                            modifier = Modifier.padding(horizontal = 6.dp).width(66.dp).heightIn(min = 48.dp)
                                .border(1.dp, edge(), shape).semantics { contentDescription = "How long" },
                            decorationBox = { inner -> Box(contentAlignment = Alignment.Center) { inner() } },
                        )
                        Control("+", Modifier.semantics { contentDescription = "More" }) { step(1) }
                    }
                    Row(Modifier.border(1.dp, edge(), shape).padding(2.dp)) {
                        for (option in listOf("minutes", "hours")) {
                            val active = option == unit
                            Box(Modifier.weight(1f).heightIn(min = 48.dp).background(if (active) c.ink else c.surface, shape)
                                .semantics { selected = active }.clickable(role = Role.RadioButton) {
                                    timed.range(option)?.let {
                                        number = amount?.coerceIn(it.min, it.max)?.toString().orEmpty()
                                        unit = option
                                    }
                                }, contentAlignment = Alignment.Center) {
                                BasicText(option, style = t.readStrong.copy(color = if (active) c.surface else c.ink))
                            }
                        }
                    }
                }
            }
        }
        BasicText(card.foot, style = t.read.copy(color = c.inkSoft, lineHeight = 22.sp),
            modifier = Modifier.padding(top = 6.dp))
    }
}

@Composable
internal fun AnswerRow(answer: Answered, title: String?) {
    val c = Rich.colors
    val label = when (answer.answer) {
        "once" -> "You allowed it once"
        "always" -> "You chose Always allow"
        "time" -> "You allowed it for a time"
        "cancel" -> "You canceled this."
        else -> "You approved this"
    }
    val place = if (answer.by == "phone") "phone" else "Mac"
    QuestionSurface {
        title?.let {
            BasicText(it, style = Rich.type.answer.copy(fontFamily = RichFonts.Newsreader, fontSize = 18.sp,
                lineHeight = 25.sp, color = c.ink))
        }
        Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            if (answer.answer != "cancel") RichIcon(RichIcons.Check, chatGold(), 18.dp)
            BasicText(label, style = Rich.type.body.copy(color = c.ink))
        }
        BasicText("On your $place, " + TimeLabels.row(answer.at, null), style = Rich.type.read.copy(color = c.inkSoft))
    }
}
