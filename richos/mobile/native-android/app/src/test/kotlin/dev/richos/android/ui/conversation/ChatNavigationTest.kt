package dev.richos.android.ui.conversation

import dev.richos.android.ui.RichApp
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

    private fun show() = runBlocking {
        val core = DevRuntime.create().core
        val data = """{"capabilities":["chats","jobs"],"companies":[{"id":"a","name":"Northwind"},{"id":"b","name":"Lumen"},{"id":"c","name":"Den"}],"chats":[{"id":"lease","title":"Lease renewal","company":"Lumen","company_id":"b"},{"id":"order","title":"Old order","company":"Den","company_id":"c","archived":true}]}"""
        core.dispatch(Action.Receive("event: hello\ndata: $data\n\n"))
        var screen by mutableStateOf(core.dispatch(Action.ShowChats))
        compose.setContent {
            RichApp(screen, { event -> event.toAction()?.let { screen = runBlocking { core.dispatch(it) } } })
        }
        core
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
