package dev.richos.android.ui.conversation

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import dev.richos.android.core.*
import dev.richos.android.design.*
import dev.richos.android.ui.UiEvent
import dev.richos.android.ui.model.ConnectionNotice
import dev.richos.android.ui.model.ScreenModel
import dev.richos.android.ui.model.TimeLabels

@Composable
internal fun chatGold() = if (Rich.colors.isDark) Rich.colors.signal else Color(0xFF715715)

@Composable
private fun Connection(model: ScreenModel) {
    val line = noticeText(model.notice) ?: if ("chats" !in model.app.capabilities)
        "This Mac needs a newer RichOS app." to "" else return
    NoticeLine(line, model.notice == ConnectionNotice.RECONNECTING,
        Modifier.padding(horizontal = 14.dp).padding(top = 8.dp).fillMaxWidth()
            .plane(RoundedCornerShape(18.dp)).padding(horizontal = 16.dp, vertical = 8.dp), centered = true)
}

@Composable
internal fun ChatHeader(model: ScreenModel, emit: (UiEvent) -> Unit) {
    val app = model.app
    val chat = app.currentChat
    val c = Rich.colors
    val t = Rich.type
    val badge = app.threads.count { it.id != chat?.id && it.visible(model.nowMs ?: System.currentTimeMillis()) && it.state in setOf("needs_you", "new", "back") }
    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp).padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween) {
        Row(Modifier.weight(1f, fill = false).heightIn(min = 52.dp).plane(CircleShape)
            .clickable(role = Role.Button, onClickLabel = "All chats") { emit(UiEvent.Chat(Action.ShowChats)) }
            .padding(start = 8.dp, end = 18.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically) {
            RichIcon(RichIcons.ChevronLeft, c.ink, 22.dp)
            if (badge > 0) Tag(badge.toString())
            Column(Modifier.padding(start = 9.dp)) {
                BasicText(chat?.name ?: "New chat", style = t.bodyStrong.copy(color = c.ink, lineHeight = 21.sp), maxLines = 1, overflow = TextOverflow.Ellipsis)
                val pick = app.newChat && chat?.companyId == null
                BasicText(chat?.company ?: if (pick) "Choose a company" else "No company",
                    style = if (pick) t.readStrong.copy(color = chatGold(), lineHeight = 20.sp) else t.read.copy(color = c.inkSoft, lineHeight = 20.sp),
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (!app.newChat && "chats" in app.capabilities && chat?.companyId != null) {
            Spacer(Modifier.width(8.dp))
            RoundButton(RichIcons.Pen, "New chat", { emit(UiEvent.Chat(Action.NewChat(chat.companyId))) })
        }
    }
    Connection(model)
}

@Composable
private fun Tag(text: String) {
    BasicText(text, style = Rich.type.readStrong.copy(color = Rich.colors.onSignal, lineHeight = 26.sp, textAlign = TextAlign.Center),
        modifier = Modifier.background(Rich.colors.signal, CircleShape).widthIn(min = 26.dp).padding(horizontal = if (text.length > 2) 11.dp else 6.dp))
}

@Composable
internal fun ChatList(
    model: ScreenModel, company: String?, choose: (String?) -> Unit, emit: (UiEvent) -> Unit,
    back: (() -> Unit)? = null, destination: String? = null,
) {
    val picking = back != null
    val app = model.app
    val c = Rich.colors
    val t = Rich.type
    val companies = app.chats.companies
    val many = companies.size > 1
    val tabIndex = if (many && company != null) companies.indexOfFirst { it.id == company } + 1 else 0
    val tab = if (tabIndex == 0) null else company
    var search by remember { mutableStateOf<String?>(null) }
    val term = search.orEmpty().trim()
    val now = model.nowMs ?: System.currentTimeMillis()
    val rows = app.chatList(if (search == null) tab else null, search, now)
    val canStart = "chats" in app.capabilities && companies.isNotEmpty()
    val found = companies.filter { many && term.isNotEmpty() && it.name.contains(term, true) }
    BackHandler(enabled = search != null && (picking || model.sheet == null)) { search = null }
    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
        Column {
            if (back != null && search == null) {
                PickerHeader("Choose a chat", back) { search = "" }
            } else Row(Modifier.padding(horizontal = if (picking) 8.dp else 14.dp).padding(top = if (picking) 0.dp else 8.dp).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(if (picking) 2.dp else 8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (search == null) {
                    Row(Modifier.plane(CircleShape).heightIn(min = 52.dp).padding(start = 8.dp, end = 20.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.size(40.dp).background(c.ground, CircleShape), contentAlignment = Alignment.Center) { Mark(24.dp) }
                        BasicText("Chats", style = t.bodyStrong.copy(color = c.ink), modifier = Modifier.semantics { heading() })
                    }
                    Spacer(Modifier.weight(1f))
                    RoundButton(RichIcons.Find, "Search", { search = "" })
                    RoundButton(RichIcons.Settings, "Settings", { emit(UiEvent.OpenSettings) })
                } else {
                    if (picking) PickerBack { search = null }
                    val focus = remember { FocusRequester() }
                    LaunchedEffect(Unit) { focus.requestFocus() }
                    Row(Modifier.fillMaxWidth().plane(CircleShape, edge = c.ink.copy(alpha = .46f)).heightIn(min = 52.dp).padding(start = 16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        RichIcon(RichIcons.Find, c.inkSoft, 20.dp)
                        BasicTextField(search.orEmpty(), { search = it }, singleLine = true, textStyle = t.read.copy(color = c.ink),
                            cursorBrush = SolidColor(c.signal), modifier = Modifier.weight(1f).padding(start = 8.dp)
                                .focusRequester(focus).semantics { contentDescription = "Search" },
                            decorationBox = { inner ->
                                Box {
                                    if (search.isNullOrEmpty()) BasicText(if (many) "Search chats and companies" else "Search chats",
                                        style = t.read.copy(color = c.inkSoft), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    inner()
                                }
                            })
                        if (picking) Close("Clear") { search = ""; focus.requestFocus() }
                        else Close("Close search") { search = null }
                    }
                }
            }
            if (!picking) Connection(model)
            if (many && search == null) {
                // Search removes the strip. Reopen it at the chosen company, even if it is far from All.
                val tabs = rememberLazyListState(initialFirstVisibleItemIndex = tabIndex)
                if (tab != null) LaunchedEffect(tabIndex) {
                    val info = tabs.layoutInfo
                    val item = info.visibleItemsInfo.firstOrNull { it.index == tabIndex } ?: return@LaunchedEffect
                    val center = (info.viewportStartOffset + info.viewportEndOffset) / 2f
                    tabs.animateScrollBy(item.offset + item.size / 2f - center)
                }
                LazyRow(state = tabs, contentPadding = PaddingValues(top = if (picking) 0.dp else 6.dp, start = 12.dp, end = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    items(listOf(Company("", "All")) + companies, key = { it.id }) { co ->
                        val id = co.id.ifEmpty { null }
                        val on = tab == id
                        Box(Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp).semantics { selected = on }
                            .clickable(role = Role.Tab) { choose(id) }.padding(horizontal = 8.dp),
                            contentAlignment = Alignment.Center) {
                            BasicText(co.name, modifier = if (picking) Modifier.widthIn(max = 230.dp) else Modifier,
                                maxLines = if (picking) 1 else Int.MAX_VALUE, overflow = TextOverflow.Ellipsis,
                                style = (if (on) t.readStrong else t.read).copy(color = if (on) c.ink else c.inkSoft))
                            if (on) Box(Modifier.matchParentSize().padding(bottom = 5.dp).wrapContentHeight(Alignment.Bottom)
                                .height(3.dp).background(c.signal, CircleShape))
                        }
                    }
                }
            }
            key(tab, search != null) {
                LazyColumn(contentPadding = PaddingValues(top = 4.dp, bottom = 92.dp)) {
                    if (!picking && search == null) item { NotificationRow(model, emit) }
                    items(found) { co ->
                        val n = app.threads.count { it.companyId == co.id && it.visible(now) }
                        Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).clickable { choose(co.id); search = null }
                            .padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                BasicText(highlight(co.name, term), style = t.bodyStrong.copy(color = c.ink))
                                BasicText("Company · $n " + if (n == 1) "chat" else "chats", style = t.read.copy(color = c.inkSoft))
                            }
                            RichIcon(RichIcons.ChevronRight, c.inkSoft, 20.dp)
                        }
                    }
                    items(rows, key = { it.id }) { row ->
                        ChatRow(row, model, many && (tab == null || search != null) || !canStart, term, now,
                            marked = row.id == destination, enabled = !picking || app.canShareTo(row, now)) {
                            emit(UiEvent.Chat(Action.SelectThread(row.id)))
                        }
                    }
                    if (rows.isEmpty() && found.isEmpty()) item {
                        val title = if (search != null) "Nothing found" else "No chats yet"
                        val hint = when {
                            search != null -> "No chat" + (if (many) " or company" else "") + " has “$term” in its name."
                            !canStart -> ""
                            else -> "Press New chat to start one" + (companies.find { it.id == tab }?.let { " in ${it.name}" } ?: "") + "."
                        }
                        EmptyHint(title, hint)
                    }
                }
            }
        }
        if (search == null && canStart) {
            Row(Modifier.align(Alignment.BottomEnd).padding(14.dp).floating(CircleShape).background(c.signal, CircleShape)
                .heightIn(min = 56.dp).clickable(role = Role.Button) { emit(UiEvent.Chat(Action.NewChat(tab))) }
                .padding(start = 18.dp, end = 22.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                RichIcon(RichIcons.Pen, c.onSignal, 22.dp)
                BasicText("New chat", style = t.bodyStrong.copy(color = c.onSignal))
            }
        }
    }
}

@Composable
private fun highlight(name: String, term: String) = buildAnnotatedString {
    append(name)
    val start = name.indexOf(term, ignoreCase = true)
    if (start >= 0 && term.isNotEmpty()) addStyle(SpanStyle(color = chatGold()), start, start + term.length)
}

@Composable
private fun Close(label: String, click: () -> Unit) {
    Box(Modifier.size(48.dp).semantics { contentDescription = label }.clickable(role = Role.Button, onClick = click),
        contentAlignment = Alignment.Center) { RichIcon(RichIcons.Close, Rich.colors.inkSoft, 20.dp) }
}

@Composable
private fun NotificationRow(model: ScreenModel, emit: (UiEvent) -> Unit) {
    val c = Rich.colors
    val t = Rich.type
    var asked by remember { mutableStateOf(false) }
    var dismissed by remember { mutableStateOf(false) }
    val on = asked && model.app.notifications.status == NotificationStatus.ON
    LaunchedEffect(on, dismissed) {
        if (on || dismissed) {
            kotlinx.coroutines.delay(3500)
            asked = false
            dismissed = false
        }
    }
    if (model.notificationOffer || dismissed || on) {
        Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp).plane(RoundedCornerShape(18.dp))
            .padding(start = 14.dp, end = 2.dp, top = 7.dp, bottom = 7.dp), verticalAlignment = Alignment.CenterVertically) {
            RichIcon(if (on) RichIcons.Check else RichIcons.Bell, c.ink, 22.dp)
            BasicText(when {
                on -> "Rich can reach you now."
                dismissed -> "You can turn this on in Settings."
                else -> "Hear back when the app is closed"
            }, modifier = Modifier.weight(1f).padding(horizontal = 8.dp), style = t.read.copy(color = c.ink, lineHeight = 21.sp))
            if (!dismissed && !on) {
                Box(Modifier.heightIn(min = 48.dp).background(c.signal, CircleShape).clickable(role = Role.Button) {
                    asked = true
                    emit(UiEvent.Notifications(true))
                }.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                    BasicText("Turn on", style = t.readStrong.copy(color = c.onSignal))
                }
                Close("Not now") { dismissed = true; emit(UiEvent.NotificationsNotNow) }
            }
        }
    }
}

@Composable
private fun ChatRow(
    chat: ConversationThread, model: ScreenModel, company: Boolean, term: String, now: Long,
    marked: Boolean, enabled: Boolean, click: () -> Unit,
) {
    val c = Rich.colors
    val t = Rich.type
    val app = model.app
    val large = LocalDensity.current.fontScale >= 1.3f
    val state = when {
        app.outbox.any { it.threadId == chat.id && it.kind in listOf("text", "voice", "attachments") } -> "waiting"
        chat.state == "working" && !app.online -> null
        else -> chat.state
    }
    val time = TimeLabels.row(chat.lastAt, now, model.zone, compact = true)
    Column(Modifier.fillMaxWidth().clickable(enabled = enabled, role = Role.Button, onClick = click).padding(horizontal = 18.dp)) {
        Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.lineFaint))
        Row(Modifier.padding(top = 9.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (marked) RichIcon(RichIcons.Check, c.onSignal, 14.dp,
                Modifier.semantics { contentDescription = "It goes here now" }.background(c.signal, CircleShape).padding(3.dp))
            val title = t.bodyStrong.copy(color = c.ink, lineHeight = 22.sp)
            if (term.isEmpty()) {
                BasicText(chat.name, Modifier.weight(1f), style = title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            } else {
                BasicText(highlight(chat.name, term), Modifier.weight(1f), style = title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            BasicText(time, style = t.stamp.copy(color = c.inkSoft))
        }
        Row(Modifier.padding(top = 2.dp).heightIn(min = 24.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            BasicText(if (company || chat.companyId == null) chat.company ?: "No company" else chat.lastWords.orEmpty(), Modifier.weight(1f),
                style = t.read.copy(color = if (state == "new") c.ink else c.inkSoft, lineHeight = 21.sp), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (chat.pinned) RichIcon(RichIcons.Pin, c.inkSoft, 17.dp, Modifier.semantics { contentDescription = "Pinned" })
            if (!large) StateTag(state)
        }
        if (large) StateTag(state)
        Spacer(Modifier.height(10.dp))
    }
}

@Composable
private fun StateTag(state: String?) {
    val c = Rich.colors
    when (state) {
        "needs_you" -> Tag("Needs you")
        "new" -> Box(Modifier.size(12.dp).background(c.signal, CircleShape).semantics { contentDescription = "New" })
        "working" -> Row(verticalAlignment = Alignment.CenterVertically) {
            repeat(3) { PulseDot(c.signal, 6.dp, 3.dp) }
            BasicText("Working", Modifier.padding(start = 4.dp), style = Rich.type.read.copy(color = c.ink))
        }
        "waiting", "paused", "back", "stopped" -> BasicText(if (state == "waiting") "Waiting to send" else state.replaceFirstChar { it.uppercase() },
            style = Rich.type.read.copy(color = c.inkSoft))
    }
}

@Composable
internal fun EmptyHint(title: String, hint: String) {
    Column(Modifier.fillMaxWidth().padding(vertical = 42.dp, horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        BasicText(title, style = Rich.type.welcome.copy(color = Rich.colors.ink, textAlign = TextAlign.Center))
        BasicText(hint, Modifier.padding(top = 6.dp), style = Rich.type.read.copy(color = Rich.colors.inkSoft, textAlign = TextAlign.Center))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun CompanyPicker(app: AppState, emit: (UiEvent) -> Unit, modifier: Modifier) {
    val c = Rich.colors
    val t = Rich.type
    val companies = app.chats.companies
    Column(modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        BasicText("New chat in", style = t.welcome.copy(color = c.ink), modifier = Modifier.padding(bottom = 12.dp))
        CompanyChoices(companies, app.currentChat?.companyId) { emit(UiEvent.Chat(Action.ChooseCompany(it.id))) }
        if (companies.size <= 5 && !WindowInsets.isImeVisible) {
            Spacer(Modifier.padding(top = 22.dp).widthIn(max = 300.dp).fillMaxWidth().height(1.dp).background(c.lineFaint))
            BasicText(MIC_HOW, Modifier.padding(top = 20.dp).widthIn(max = 300.dp), style = t.read.copy(color = c.ink, lineHeight = 1.55.em, textAlign = TextAlign.Center))
        }
    }
}

@Composable
internal fun CompanyChoices(companies: List<Company>, checked: String?, pick: (Company) -> Unit) {
    val c = Rich.colors
    val t = Rich.type
    Column(Modifier.plane(RoundedCornerShape(20.dp))) {
        companies.forEachIndexed { i, co ->
            val selectedCompany = checked == co.id
            if (i > 0) Spacer(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(1.dp).background(c.lineFaint))
            Row(Modifier.heightIn(min = 50.dp).fillMaxWidth().semantics { selected = selectedCompany }
                .clickable(role = Role.RadioButton) { pick(co) }.padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically) {
                BasicText(co.name, Modifier.weight(1f), style = (if (selectedCompany) t.bodyStrong else t.body).copy(color = c.ink))
                if (selectedCompany) RichIcon(RichIcons.Check, c.onSignal, 18.dp, Modifier.background(c.signal, CircleShape).padding(3.dp))
                else Box(Modifier.size(24.dp).border(2.dp, c.ink.copy(alpha = .46f), CircleShape))
            }
        }
    }
}

@Composable
internal fun PickerHeader(title: String, back: () -> Unit, search: (() -> Unit)? = null) {
    Row(Modifier.padding(horizontal = 8.dp).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        PickerBack(back)
        BasicText(title, Modifier.weight(1f).semantics { heading() },
            style = Rich.type.dialogTitle.copy(fontSize = 24.sp, color = Rich.colors.ink, textAlign = TextAlign.Center))
        if (search == null) Spacer(Modifier.width(48.dp))
        else Box(Modifier.size(48.dp).semantics { contentDescription = "Search" }
            .clickable(role = Role.Button, onClick = search), contentAlignment = Alignment.Center) {
            RichIcon(RichIcons.Find, Rich.colors.ink, 23.dp)
        }
    }
}

@Composable
private fun PickerBack(back: () -> Unit) {
    Box(Modifier.size(48.dp).semantics { contentDescription = "Back" }
        .clickable(role = Role.Button, onClick = back), contentAlignment = Alignment.Center) {
        RichIcon(RichIcons.ChevronLeft, Rich.colors.ink, 23.dp)
    }
}
