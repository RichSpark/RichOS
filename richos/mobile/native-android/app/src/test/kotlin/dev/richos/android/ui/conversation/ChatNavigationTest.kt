package dev.richos.android.ui.conversation

import dev.richos.android.ui.RichApp
import dev.richos.android.design.RichTheme
import dev.richos.android.ui.attach.RichFileRows
import dev.richos.android.ui.model.RichFileCard
import dev.richos.android.ui.model.TimeLabels
import dev.richos.android.ui.toAction

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createComposeRule
import dev.richos.android.core.*
import dev.richos.android.core.dev.DevRuntime
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.junit.Assert.assertEquals

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], application = Application::class, qualifiers = "w360dp-h806dp-xhdpi")
class ChatNavigationTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule val images = org.junit.rules.TemporaryFolder()

    private var screen by mutableStateOf<AppState?>(null)
    private fun show() = runBlocking {
        val core = DevRuntime.create().core
        val data = """{"capabilities":["chats","jobs"],"companies":[{"id":"a","name":"Northwind"},{"id":"b","name":"Lumen"},{"id":"c","name":"Den"}],"chats":[{"id":"lease","title":"Lease renewal","company":"Lumen","company_id":"b"},{"id":"order","title":"Old order","company":"Den","company_id":"c","archived":true}]}"""
        core.dispatch(Action.Receive("event: hello\ndata: $data\n\n"))
        screen = core.dispatch(Action.ShowChats)
        compose.setContent {
            RichApp(screen!!, { event -> event.toAction()?.let { screen = runBlocking { core.dispatch(it) } } })
        }
        core
    }

    private fun job(state: String, okay: String = "null"): RichCore {
        val core = show()
        compose.onNodeWithText("Lease renewal").performClick()
        compose.waitForIdle()
        val job = """{"id":"shown","thread_id":"lease","state":"$state","changed_at":"2026-12-29T15:12:00.000Z","okay":$okay}"""
        compose.runOnIdle {
            runBlocking {
                core.dispatch(Action.Receive("event: job\ndata: {\"job\":$job}\n\n"))
                screen = core.dispatch(Action.Network(true))
            }
        }
        compose.waitForIdle()
        return core
    }

    @Test fun chatDatesUseLocalDaysAndKeepTheClockInTheConversation() {
        val zone = java.time.ZoneId.of("America/New_York")
        val now = java.time.Instant.parse("2026-09-30T05:00:00Z").toEpochMilli()
        val yesterday = "2026-09-30T03:00:00Z"
        assertEquals("1:00 AM", TimeLabels.row("2026-09-30T05:00:00Z", now, zone, compact = true))
        assertEquals("Yesterday", TimeLabels.row(yesterday, now, zone, compact = true))
        assertEquals("Yesterday 11:00 PM", TimeLabels.row(yesterday, now, zone))
        assertEquals("Sep 28", TimeLabels.row("2026-09-28T12:00:00Z", now, zone, compact = true))
    }

    @Test fun chatsOnlyLayOutTheVisibleRowsAndCompanyTabs() {
        show()
        compose.runOnIdle {
            val state = screen!!
            screen = state.copy(
                chats = state.chats.copy(companies = (1..12).map { Company("$it", "Firm $it") }),
                threads = (1..20).map {
                    val company = if (it == 20) "12" else "1"
                    ConversationThread("id$it", "Topic $it", companyId = company, company = "Firm $company",
                        lastAt = "2026-09-30T12:57:00Z")
                },
                messages = (1..100).map {
                    dev.richos.android.core.protocol.Row("m$it", "id1", it.toLong(), "assistant", text = "Reply $it")
                },
            )
        }
        compose.onNodeWithText("Topic 1").assertIsDisplayed()
        compose.onNodeWithText("Topic 20").assertDoesNotExist()
        compose.onNodeWithText("Reply 1").assertDoesNotExist()
        compose.onNodeWithText("Reply 100").assertDoesNotExist()
        compose.onNodeWithText("Firm 12").assertDoesNotExist()
        compose.onNode(hasScrollToIndexAction() and hasAnyDescendant(hasText("All"))).performScrollToIndex(12)
        compose.onNodeWithText("Firm 12").assertIsDisplayed().performClick()
        compose.onNodeWithText("Topic 20").assertIsDisplayed()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithContentDescription("Search").performTextInput("irm 7")
        compose.onNodeWithText("Firm 7").performClick()
        compose.onNodeWithText("Firm 7").assertIsDisplayed().assertIsSelected()
        compose.onNodeWithText("Firm 6").assertIsDisplayed()
        compose.onNodeWithText("Firm 8").assertIsDisplayed()
    }

    @Test fun offlineQueueOffersRetryOnlyInItsChatBeforeTheFirstAttempt() {
        show()
        compose.onNodeWithText("Lease renewal").performClick()
        val pending = OutboxItem(clientId = "waiting", threadId = "lease", kind = "text", text = "Ready",
            state = OutboxState.WAITING, attempts = 0, queuedAt = "2026-12-29T15:12:00.000Z")
        compose.runOnIdle {
            screen = screen!!.copy(online = false, chats = screen!!.chats.copy(loaded = emptySet()), lastSend = null,
                outbox = listOf(pending, pending.copy(clientId = "other", threadId = "order")))
        }
        compose.onNodeWithText("Try now").assertIsDisplayed()
        compose.onNodeWithText("One message will go", substring = true).assertIsDisplayed()
        compose.onNodeWithText("This is the beginning of this chat.").assertDoesNotExist()
        compose.runOnIdle { screen = screen!!.copy(outbox = listOf(pending.copy(threadId = "order"))) }
        compose.onNodeWithText("Try now").assertDoesNotExist()
    }

    @Test fun uncachedChatExplanationIsCenteredAboveTheComposer() {
        show()
        compose.onNodeWithText("Lease renewal").performClick()
        compose.runOnIdle { screen = screen!!.copy(online = false, chats = screen!!.chats.copy(loaded = emptySet())) }
        val title = compose.onNodeWithText("Not on this phone yet").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val body = compose.onNodeWithText("This chat opens", substring = true).fetchSemanticsNode().boundsInRoot
        val screenHeight = compose.onRoot().fetchSemanticsNode().boundsInRoot.height
        assertEquals(0.5f, (title.top + body.bottom) / (2 * screenHeight), 0.08f)
    }

    @Test fun reconnectingKeepsTheReassuranceTogetherBelowTheTitle() {
        show()
        compose.runOnIdle {
            screen = screen!!.copy(connection = ConnectionState(notice = ConnectionReason.RECONNECTING))
        }
        compose.onNodeWithText("Reconnecting…\nYour messages are saved.", substring = true).assertIsDisplayed()
    }

    @Test fun stopOnTheJobLineNamesTheShownJob() {
        val core = job("working")
        compose.onNodeWithText("Rich is working on your Mac").assertIsDisplayed()
        compose.runOnIdle { screen = runBlocking { core.dispatch(Action.Network(false)) } }
        compose.onNodeWithText("No word from your Mac").assertIsDisplayed()
        compose.onNodeWithText("Stop").performClick()
        compose.onNodeWithText("Stop has not reached your Mac yet").assertIsDisplayed()
        assertEquals("shown", core.state.outbox.single().jobId)
    }

    @Test fun aPictureAndItsFileNameAreOneOpenAction() {
        val preview = images.newFile("preview.jpg")
        preview.outputStream().use {
            android.graphics.Bitmap.createBitmap(16, 12, android.graphics.Bitmap.Config.ARGB_8888)
                .compress(android.graphics.Bitmap.CompressFormat.JPEG, 90, it)
        }
        val file = RichFile("aerial", "Aerial view.jpg", "JPG", meta = "JPG · 233 KB")
        val events = mutableListOf<dev.richos.android.ui.UiEvent>()
        compose.setContent {
            RichTheme(Theme.LIGHT) {
                RichFileRows(listOf(RichFileCard(file, null, preview.path)), { events.add(it) })
            }
        }
        compose.onAllNodes(hasClickAction()).assertCountEquals(1)
        compose.onNodeWithTag("rich-file").performClick()
        assertEquals(Action.OpenRichFile(file.id), events.single().toAction())
    }

    @Test fun longApprovalOpensAtTheJobBeforeTheButtons() {
        val foot = "This is what you are allowing. ".repeat(48)
        job("waiting", """{"id":"tall","title":"Let Rich use your Mac?","kind":"first","rows":[["The job","Order copies"]],"foot":"$foot","choices":[{"id":"once","label":"Allow once"}]}""")
        compose.onNodeWithText("Let Rich use your Mac?").assertIsDisplayed()
        compose.onNodeWithText("Order copies").assertIsDisplayed()
    }

    @Test fun typingTheDurationChangesTheOfferAndTheAnswerTogether() {
        val core = job("waiting", """{"id":"timed","title":"Use the Mac?","kind":"first","rows":[],"foot":"Foot","choices":[{"id":"time","label":"Allow all for the next 2 hours","unit":"hours","length":2,"minutes":{"min":1,"max":99},"hours":{"min":1,"max":24}}]}""")
        compose.onNodeWithContentDescription("Change the time").performClick()
        compose.onNodeWithText("minutes").performClick()
        val number = compose.onNodeWithContentDescription("How long")
        number.performTextClearance()
        compose.onNodeWithText("Allow all for the next 2 minutes").assertDoesNotExist()
        number.performTextReplacement("45")
        compose.runOnIdle { screen = runBlocking { core.dispatch(Action.Network(false)) } }
        compose.onNodeWithText("Allow all for the next 45 minutes").performClick()
        compose.waitForIdle()
        assertEquals(true, core.state.outbox.single().wire!!.contains("\"length\":45,\"unit\":\"minutes\""))
    }

    @Test fun timedAnswerSendsTheShownAmountAndUnit() {
        val core = job("waiting", """{"id":"shown-card","title":"Use the Mac?","kind":"first","rows":[],"foot":"Foot",
            "choices":[{"id":"once","label":"Allow once"},{"id":"time","label":"Allow all for the next 2 hours",
            "unit":"hours","length":2,"minutes":{"min":1,"max":99},"hours":{"min":1,"max":24}},
            {"id":"always","label":"Always allow"},{"id":"cancel","label":"Cancel"}]}""".replace("\n",""))
        compose.onNodeWithText("Allow once").assertExists()
        compose.onNodeWithText("Always allow").assertExists()
        compose.onNodeWithContentDescription("Change the time").performClick()
        compose.onNodeWithText("minutes").performClick()
        compose.onNodeWithContentDescription("More").performClick()
        compose.runOnIdle { screen = runBlocking { core.dispatch(Action.Network(false)) } }
        compose.onNodeWithText("Allow all for the next 3 minutes").performClick()
        compose.waitForIdle()
        val press = core.state.outbox.single()
        assertEquals("shown-card", press.okayId)
        assertEquals(true, press.wire!!.contains("\"length\":3,\"unit\":\"minutes\""))
    }

    @Test fun richWordsHideStreamingMarksAndLayOutTableCells() {
        for (piece in listOf("*", "**", "**Ready", "**Ready*", "**Ready**")) {
            assertEquals(piece.trim('*'), emphasis(piece, true).text)
        }
        val core = show()
        compose.onNodeWithText("Lease renewal").performClick()
        compose.runOnIdle {
            val row = """{"thread_id":"lease","cursor":1,"id":"delivery","role":"rich","text":"## Delivery\n**Ready** now\n- Check\n| Order | Total |\n| --- | --- |\n| Books | 12 |","complete":true}"""
            screen = runBlocking { core.dispatch(Action.Receive("event: message\ndata: $row\n\n")) }
        }
        for (line in listOf("Delivery", "Ready now", "Check", "Order", "Books", "12")) {
            compose.onNodeWithText(line).assertExists()
        }
    }

    @Test fun keyboardWaitsForTheCompany() {
        show()
        compose.onNodeWithText("New chat").performClick()
        compose.onNodeWithTag("message-field").assertIsNotFocused()
        compose.onNodeWithText("Lumen").performClick()
        compose.onNodeWithTag("message-field").assertIsFocused()
    }

    @Test fun chooseSendSearchAndReturn() {
        val core = show()
        compose.onNodeWithText("New chat").performClick()
        compose.onNodeWithText("Choose a company").assertIsDisplayed()
        compose.onNodeWithTag("message-field").performTextInput("Keep here")
        compose.onNodeWithContentDescription("Send message").performClick()
        compose.onNodeWithText("Choose a company first.").assertIsDisplayed()
        compose.onNodeWithText("Lumen").performClick()
        compose.waitForIdle()
        assertEquals("b", core.state.currentChat?.companyId)
        assertEquals("Keep here", core.state.draft)
        compose.onNodeWithContentDescription("Send message").performClick()
        compose.waitForIdle()
        assertEquals("b", core.state.outbox.single().startCompany)
        compose.onNodeWithText("New chat").performClick()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithContentDescription("Search").performTextInput("order")
        compose.onNodeWithText("Old order").performClick()
        compose.waitForIdle()
        assertEquals("order", core.state.selectedThreadId)
    }
}
