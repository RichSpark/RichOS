package dev.richos.android.ui

import android.app.Application
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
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
        compose.setContent {
            RichTheme(theme) { ShareSheetView(sheet, 25, { events.add(it) }, overApp = true) }
        }
    }

    @Test fun changeCompanyAndChatWithoutSending() {
        val first = ConversationThread("a", "Budget", companyId = "one", company = "Harbor")
        val second = ConversationThread("b", "Budget", companyId = "two", company = "Lumen")
        val selection = androidx.compose.runtime.mutableStateOf(first)
        compose.setContent {
            RichTheme(Theme.LIGHT) {
                ShareSheetView(ShareSheet(ShareKind.PHOTO, caption = "Notes", destination = selection.value),
                    25, { events.add(it) }, overApp = true, chats = listOf(first, second), choose = { selection.value = it })
            }
        }
        compose.onNodeWithText("Harbor").performClick()
        compose.onNodeWithText("Lumen · Budget").performClick()
        compose.onNodeWithText("Lumen").assertIsDisplayed()
        assertEquals(second, selection.value)
        assertTrue(events.isEmpty())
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
