package dev.richos.android.ui.conversation

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import dev.richos.android.design.Rich

private val headingLine = Regex("^#{1,4} +(.+)")
private val listLine = Regex("""^ *(\d+[.)]|[-*+]) +(.+)""")
private val separator = Regex(":?-{3,}:?")
private val amount = Regex("""[-+£€$]?\d[\d., ]*%?""")

// Only Rich's words. Keep the original text intact in the cache and the user's messages.
internal fun emphasis(text: String, partial: Boolean) = buildAnnotatedString {
    var start = 0
    while (true) {
        val open = text.indexOf("**", start)
        if (open < 0) {
            val last = text.substring(start)
            append(if (partial) last.removeSuffix("*") else last)
            break
        }
        append(text.substring(start, open))
        val close = text.indexOf("**", open + 2)
        if (close < 0 && !partial) {
            append(text.substring(open))
            break
        }
        withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) {
            append(if (close < 0) text.substring(open + 2).removeSuffix("*") else text.substring(open + 2, close))
        }
        if (close < 0) break
        start = close + 2
    }
}

private fun cells(line: String) = line.trim().removePrefix("|").removeSuffix("|").split('|').map { it.trim() }

@Composable
internal fun RichWords(text: String, style: TextStyle, streaming: Boolean, unfinished: Boolean) {
    if (!text.contains('*') && !text.contains('|') && !text.contains('#') &&
        !text.contains("\n") && !listLine.matches(text)) {
        if (streaming) StreamingText(AnnotatedString(text), style)
        else BasicText(if (unfinished) text.trimEnd() + "…" else text, style = style)
        return
    }
    val lines = remember(text) { text.lines() }
    var index = 0
    var lastWasList = false
    var lastWasHeading = false
    while (index < lines.size) {
        val line = lines[index]
        val last = index == lines.lastIndex
        if (line.isBlank() && !last) { index++; continue }
        val title = headingLine.matchEntire(line)
        val item = listLine.matchEntire(line)
        if (index > 0) Spacer(Modifier.height(when {
            item != null && lastWasList -> 4.dp
            lastWasHeading -> 7.dp
            else -> 12.dp
        }))
        lastWasHeading = title != null
        lastWasList = item != null
        if ('|' in line && !last && cells(lines[index + 1]).all { separator.matches(it) }) {
            val table = mutableListOf(cells(line))
            index += 2
            while (index < lines.size && '|' in lines[index]) table += cells(lines[index++])
            ReplyTable(table, style)
            continue
        }
        val raw = title?.groupValues?.get(1) ?: item?.groupValues?.get(2) ?: line
        val words = remember(raw, last, streaming, unfinished) {
            val marked = emphasis(raw, last && (streaming || unfinished))
            if (last && unfinished) marked + AnnotatedString("…") else marked
        }
        val bodyStyle = if (title == null) style else style.copy(fontSize = style.fontSize * 1.06f,
            fontWeight = FontWeight.SemiBold, lineHeight = 1.35.em)
        Row(if (title != null) Modifier.semantics { heading() } else Modifier) {
            if (item != null) {
                val mark = item.groupValues[1]
                BasicText(if (mark.first().isDigit()) mark else "•", Modifier.widthIn(min = 27.dp).padding(end = 6.dp),
                    style = style.copy(textAlign = TextAlign.End))
            }
            if (last && streaming) StreamingText(words, bodyStyle) else BasicText(words, style = bodyStyle)
        }
        index++
    }
}

@Composable
private fun ReplyTable(rows: List<List<String>>, style: TextStyle) {
    Row(Modifier.horizontalScroll(rememberScrollState())) {
        for (column in rows.first().indices) {
            val numeric = rows.drop(1).all { amount.matches(it.getOrNull(column).orEmpty()) }
            Column(Modifier.width(IntrinsicSize.Max)) {
                rows.forEachIndexed { i, fields ->
                    BasicText(emphasis(fields.getOrNull(column).orEmpty(), false),
                        Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp),
                        style = style.copy(fontWeight = if (i == 0) FontWeight.SemiBold else style.fontWeight,
                            textAlign = if (numeric) TextAlign.End else TextAlign.Start))
                    Spacer(Modifier.fillMaxWidth().height(1.dp).background(Rich.colors.lineFaint))
                }
            }
        }
    }
}
