package xyz.block.buzz.mobile

import android.Manifest
import android.app.Notification
import android.os.Build
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.fail

/** A conversation's notification on the real platform, as later answers add to it. */
@RunWith(AndroidJUnit4::class)
class PushWakeConversationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val manager = NotificationManagerCompat.from(context)
    private val notifier = WakeNotifier(context)
    private val now = System.currentTimeMillis()

    @Before fun setUp() {
        if (Build.VERSION.SDK_INT >= 33) {
            InstrumentationRegistry.getInstrumentation().uiAutomation
                .grantRuntimePermission(context.packageName, Manifest.permission.POST_NOTIFICATIONS)
        }
        notifier.createChannels()
        manager.cancelAll()
    }

    @After fun tearDown() = manager.cancelAll()

    private fun post(id: String, at: Long, late: Boolean) = notifier.postConversations(
        listOf(
            WakeNotification(
                eventId = id.padEnd(64, '0'),
                createdAtMillis = at,
                title = "Friend",
                body = id,
                conversationId = "community:room",
                conversationTitle = "#room",
                category = WakeCategory.MENTION,
                target = mapOf("communityId" to "community", "channelId" to "room", "eventId" to id.padEnd(64, '0')),
                senderKey = "friend",
            ),
        ),
        emptyMap(),
        silent = false,
        late = late,
    )

    private fun texts(notification: Notification) =
        NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(notification)!!.messages.map { it.text }

    private fun showing(vararg expected: String): Notification {
        val deadline = SystemClock.elapsedRealtime() + 5_000
        var seen: List<CharSequence?>? = null
        while (SystemClock.elapsedRealtime() < deadline) {
            val posted = manager.activeNotifications.firstOrNull { it.tag == "conversation:community:room" }?.notification
            seen = posted?.let(::texts)
            if (posted != null && seen == expected.toList()) return posted
            Thread.sleep(50)
        }
        fail("The conversation shows $seen")
    }

    @Test fun aLateOlderMessageLeavesTheConversationOnItsNewest() {
        post("newer", now, late = false)
        val before = showing("newer")

        post("older", now - 60_000, late = true)

        val after = showing("older", "newer")
        assertEquals(before.`when`, after.`when`)
    }

    @Test fun aLateNewerMessageMovesTheConversationToIt() {
        post("older", now - 60_000, late = false)
        val before = showing("older")

        post("newer", now, late = true)

        assertNotEquals(before.`when`, showing("older", "newer").`when`)
    }
}
