package dev.richos.android.ui

import android.app.Application
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import dev.richos.android.core.AppState
import dev.richos.android.core.Chats
import dev.richos.android.core.Company
import dev.richos.android.core.Session
import dev.richos.android.core.ConversationThread
import dev.richos.android.core.Theme
import dev.richos.android.design.RichTheme
import dev.richos.android.ui.attach.ShareSheetView
import dev.richos.android.ui.model.ShareKind
import dev.richos.android.ui.model.ShareSheet
import dev.richos.android.ui.model.ShareStage
import dev.richos.android.ui.catalog.ScreenCatalog
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/**
 * G1 (UX audit richos-hq fffe1d1d §4.2): no user ever sees the mockup's sample "Sam’s Mac". While
 * the Mac reports no name, Settings reads "Paired with your Mac". The share sheet identifies
 * its destination by the company and chat the Mac supplied (round 168).
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], application = Application::class, qualifiers = "w360dp-h640dp-xhdpi")
class MacNameTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(id: String) {
        compose.setContent { RichApp(ScreenCatalog.model(id, Theme.DARK, 360f), onEvent = { }) }
        compose.waitForIdle()
    }

    @Test
    fun `Settings names the paired Mac as your Mac`() {
        show("settings")
        compose.onNodeWithText("Paired with your Mac").performScrollTo().assertIsDisplayed()
    }

    @Test
    fun `the share sheet names the destination instead of the Mac`() {
        show("share-compose")
        compose.onNodeWithText("Harbor Analytics").assertIsDisplayed()
        compose.onNodeWithText("January board meeting").assertIsDisplayed()
        compose.onNodeWithText("Rich on your Mac", substring = true).assertDoesNotExist()
        compose.onNodeWithText("The reply comes in RichConnect.").performScrollTo().assertIsDisplayed()
    }

    private val events = mutableListOf<UiEvent>()

    private fun show(sheet: ShareSheet, theme: Theme = Theme.DARK) {
        val current = androidx.compose.runtime.mutableStateOf(sheet)
        compose.setContent {
            RichTheme(theme) { ShareSheetView(current.value, 25, { events.add(it) }, overApp = true, edit = { current.value = it }) }
        }
    }

    private val first = ConversationThread("a", "Budget", companyId = "one", company = "Harbor")
    private val second = ConversationThread("b", "Budget", companyId = "two", company = "Lumen")
    private val choices = listOf(Company("one", "Harbor"), Company("two", "Lumen"), Company("three", "Den"))

    private fun picker(empty: Boolean = false, current: ConversationThread = first, others: List<ConversationThread> = listOf(second)): androidx.compose.runtime.MutableState<ShareSheet> {
        val state = AppState.of(Session(
            chats = Chats(enabled = true, companies = choices), capabilities = listOf("chats"),
            threads = if (empty) emptyList() else listOf(current) + others, selectedThreadId = if (empty) null else current.id,
        ), emptyList(), null, null)
        val sheet = androidx.compose.runtime.mutableStateOf(ShareSheet(ShareKind.PHOTO, caption = "Notes", destination = state.shareDestination))
        compose.setContent {
            RichTheme(Theme.LIGHT) {
                ShareSheetView(sheet.value, 25, { events.add(it) }, overApp = true, app = state, edit = { sheet.value = it })
            }
        }
        return sheet
    }

    @Test fun changeCompanyAndChatWithoutSending() {
        val selected = picker()
        compose.onNodeWithContentDescription("Add a message").performTextReplacement("Keep this note")
        compose.onNodeWithText("Change").performClick()
        compose.onNodeWithText("Choose a chat").assertIsDisplayed()
        compose.onNodeWithContentDescription("It goes here now").assertExists()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithContentDescription("Search").performTextReplacement("Lum")
        compose.onNodeWithText("Lumen").performClick()
        compose.onNodeWithText("Budget").performClick()
        compose.onNodeWithText("Lumen").assertIsDisplayed()
        compose.onNodeWithText("Keep this note").assertIsDisplayed()
        assertEquals(second, selected.value.destination)
        assertTrue(events.isEmpty())
        compose.onNodeWithText("Send").performClick()
        assertEquals(listOf(UiEvent.ShareSend), events)
    }

    @Test fun backFromSearchAndThenChatsKeepsTheOriginalDestination() {
        val selected = picker()
        compose.onNodeWithText("Change").performClick()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithContentDescription("Search").performTextReplacement("Nothing here")
        compose.onNodeWithText("Nothing found").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithText("Choose a chat").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").performClick()
        assertEquals(first, selected.value.destination)
        compose.onNodeWithText("Notes").assertIsDisplayed()
        compose.onNodeWithText("Send").performClick()
        assertEquals(listOf(UiEvent.ShareSend), events)
    }

    @Test fun newChatFromAllOrFromATab() {
        val selected = picker()
        compose.onNodeWithText("Budget").performClick()
        compose.onNodeWithText("New chat").performClick()
        compose.onNodeWithText("New chat in").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithText("Choose a chat").assertIsDisplayed()
        compose.onNodeWithText("New chat").performClick()
        compose.onNodeWithText("Lumen").performClick()
        assertEquals(choices[1], selected.value.newCompany)
        assertEquals(null, selected.value.destination)
        compose.onNodeWithText("Change").performClick()
        compose.onNodeWithText("Den").performClick()
        compose.onNodeWithText("New chat").performClick()
        assertEquals(choices[2], selected.value.newCompany)
        compose.onNodeWithText("Notes").assertIsDisplayed()
        assertTrue(events.isEmpty())
    }

    @Test fun unboundConversationNamesNoCompanyAndSendsDirectly() {
        val chat = ConversationThread("unbound", "Notes for May")
        val selected = picker(current = chat)
        compose.onNodeWithText("No company").assertIsDisplayed()
        compose.onNodeWithText("Send").performClick()
        assertEquals(chat, selected.value.destination)
        assertEquals(listOf(UiEvent.ShareSend), events)
    }

    @Test fun anArchivedDestinationStillLetsMePickAnExistingChat() {
        val selected = picker(current = first.copy(archived = true))
        compose.onNodeWithText("New chat").assertIsDisplayed()
        compose.onNodeWithText("Choose a company").performClick()
        compose.onNodeWithText("Choose a chat").assertIsDisplayed()
        compose.onNodeWithText("Budget").performClick()
        assertEquals(second, selected.value.destination)
        compose.onNodeWithText("Notes").assertIsDisplayed()
        assertTrue(events.isEmpty())
    }

    @Test fun backFromSendWithoutACompanyOffersChatsBeforeReturningToTheDraft() {
        val draft = ConversationThread("phone:42", "New chat", titled = false)
        val selected = picker(current = draft)
        compose.onNodeWithText("Send").performClick()
        compose.onNodeWithText("New chat in").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithText("Choose a chat").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithText("Notes").assertIsDisplayed()
        assertEquals(draft, selected.value.destination)
        assertTrue(events.isEmpty())
    }

    @Test fun theOnlyEmptyDraftOpensCompaniesDirectly() {
        val draft = ConversationThread("phone:42", "New chat", titled = false)
        val selected = picker(current = draft, others = emptyList())
        compose.onNodeWithText("Choose a company").performClick()
        compose.onNodeWithText("New chat in").assertIsDisplayed()
        compose.onNodeWithText("Lumen").performClick()
        assertEquals(draft.id, selected.value.destination?.id)
        assertEquals("two", selected.value.newCompany?.id)
        assertTrue(events.isEmpty())
    }

    @Test fun choosingACompanyForTheDraftKeepsItsId() {
        val draft = ConversationThread("phone:42", "New chat", titled = false)
        val selected = picker(current = draft)
        compose.onNodeWithText("Choose a company").assertIsDisplayed()
        compose.onNodeWithText("Send").performClick()
        assertTrue(events.isEmpty())
        compose.onNodeWithText("Lumen").performClick()
        assertEquals(draft.id, selected.value.destination?.id)
        assertEquals("two", selected.value.newCompany?.id)
        compose.onNodeWithText("Send").performClick()
        assertEquals(listOf(UiEvent.ShareSend), events)
    }

    @Test fun noChatSendAsksForTheCompanyAndDoesNotSend() {
        val selected = picker(empty = true)
        compose.onNodeWithText("Choose a company").assertIsDisplayed()
        compose.onNodeWithText("Send").performClick()
        compose.onNodeWithText("New chat in").assertIsDisplayed()
        assertTrue(events.isEmpty())
        compose.onNodeWithText("Lumen").performClick()
        assertEquals(choices[1], selected.value.newCompany)
        compose.onNodeWithText("Send").performClick()
        assertEquals(listOf(UiEvent.ShareSend), events)
    }

    @Test fun addAMessageIsEditable() {
        show(ShareSheet(ShareKind.PHOTO, destination = ConversationThread("a", "Planning")))
        compose.onNodeWithContentDescription("Add a message").performTextReplacement("Compare these")
        compose.onNodeWithText("Compare these").assertIsDisplayed()
        assertTrue(events.isEmpty())
    }

    @Test fun savedExplainsWhereAndWhen() {
        show(ShareSheet(ShareKind.PHOTO, ShareStage.SAVED))
        compose.onNodeWithText("Saved for Rich").assertIsDisplayed()
        compose.onNodeWithText("Your Mac is out of reach. This waits on your phone and goes as soon as your Mac is back.").assertIsDisplayed()
    }

    @Test fun longNamesStayAboveTheSharedText() {
        val company = "Whitfield, Harrington and Sons Commercial Property Management"
        val title = "Compare the warehouse leases in Dallas, Memphis and Columbus before the January board meeting"
        val text = "A long message. ".repeat(80)
        show(ShareSheet(ShareKind.PHOTO, caption = text, destination = ConversationThread("a", title, company = company)))
        fun bounds(s: String) = compose.onNodeWithText(s).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val header = bounds("Send to Rich")
        val companyRow = bounds(company)
        val chatRow = bounds(title)
        assertTrue(header.bottom <= companyRow.top && companyRow.bottom <= chatRow.top)
        assertEquals(companyRow.left, chatRow.left, 1f)
        assertTrue(companyRow.height > bounds("Company").height)
        assertTrue(chatRow.height > bounds("Chat").height)
        compose.onNodeWithText("Send").performClick()
        assertEquals(listOf(UiEvent.ShareSend), events)
        compose.onNodeWithText("The reply comes in RichConnect.").performScrollTo().assertIsDisplayed()
    }

    @Test fun anOlderMacNamesOnlyTheChat() {
        show(ShareSheet(ShareKind.PHOTO, caption = "Notes", destination = ConversationThread("planning", "Planning")), Theme.LIGHT)
        compose.onNodeWithText("Company").assertDoesNotExist()
        compose.onNodeWithText("Chat").assertIsDisplayed()
        compose.onNodeWithText("Planning").assertIsDisplayed()
        compose.onNodeWithText("Cancel").performClick()
        assertEquals(listOf(UiEvent.ShareCancel), events)
    }

    @Test fun noChatHasOpenAndCancelWithoutSend() {
        show(ShareSheet(ShareKind.PHOTO, ShareStage.NO_CHAT))
        compose.onNodeWithText("This phone has no chat with Rich yet").assertIsDisplayed()
        compose.onNodeWithText("Open RichConnect while your Mac is on. Once you see your chat there, share this again.").assertIsDisplayed()
        compose.onNodeWithText("Send").assertDoesNotExist()
        compose.onNodeWithText("Open RichConnect").performClick()
        compose.onNodeWithText("Cancel").performClick()
        assertEquals(listOf(UiEvent.ShareOpenApp, UiEvent.ShareCancel), events)
    }

    @Test
    fun `no sample name is left in the app's own source`() {
        val main = File("src/main")
        assertTrue("run from the app module: ${main.absolutePath}", File(main, "AndroidManifest.xml").isFile)
        val offenders = main.walkTopDown().filter { it.isFile && (it.extension == "kt" || it.extension == "xml") }
            .flatMap { f -> f.readLines().mapIndexedNotNull { i, line -> "${f.path}:${i + 1}".takeIf { "Alex" in code(line) } } }
            .toList()
        assertEquals(emptyList<String>(), offenders)
    }

    /** The line without its comment, so a comment may still cite the audit. */
    private fun code(line: String): String {
        val t = line.trim()
        if (t.startsWith("//") || t.startsWith("*") || t.startsWith("/*") || t.startsWith("<!--")) return ""
        return line.substringBefore(" //")
    }
}
