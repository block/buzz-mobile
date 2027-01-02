package xyz.block.buzz.mobile

import kotlin.test.Test
import kotlin.test.assertEquals

/** What is left of the generic notification when a wake ends. */
class PushWakeOutcomeTest {
    private class Notifier : GenericNotifier {
        val calls = mutableListOf<String>()
        var showing = false

        override fun postGeneric(silent: Boolean, lost: Boolean) {
            calls += if (silent) "silent" else "alert"
            showing = true
        }

        override fun cancelGeneric() {
            showing = false
        }

        override fun keepGeneric(shownThisWake: Boolean, silent: Boolean): Boolean {
            postGeneric(silent, lost = true)
            return true
        }
    }

    private val notifier = Notifier()
    private val outcome = PushWakeOutcome(notifier)
    private val nothing = emptyMap<String, Any>()
    private val pending = mapOf("groupsPending" to true)
    private val incomplete = mapOf("incomplete" to true)

    private fun groups(map: Map<String, Any>, named: Boolean) = outcome.groups(map, named, outcome.answers)

    private fun ends(vararg calls: String, showing: Boolean = calls.isNotEmpty()) {
        outcome.finish()
        assertEquals(calls.toList(), notifier.calls)
        assertEquals(showing, notifier.showing)
    }

    @Test fun `a group lookup that failed leaves one generic alert`() {
        outcome.answer(pending, named = false)
        groups(incomplete + ("failure" to "timeout"), named = false)
        assertEquals(WakeOutcome.TIMEOUT, outcome.measurement(false))
        ends("alert")
    }

    @Test fun `a group lookup that never answered leaves one generic alert`() {
        outcome.answer(pending, named = false)
        ends("alert")
        assertEquals(WakeOutcome.EXPIRED, outcome.measurement(true))
    }

    @Test fun `a generic alert already up waits for the group lookup and never sounds twice`() {
        outcome.showGeneric()
        outcome.answer(pending, named = false)
        groups(incomplete, named = false)
        ends("alert")
    }

    @Test fun `a named group mention replaces the generic alert`() {
        outcome.showGeneric()
        outcome.answer(pending, named = false)
        groups(incomplete, named = true)
        assertEquals(WakeOutcome.SHOWN, outcome.measurement(false))
        ends("alert", showing = false)
    }

    @Test fun `a group lookup that found nothing clears the generic alert`() {
        outcome.showGeneric()
        outcome.answer(pending, named = false)
        groups(nothing, named = false)
        assertEquals(WakeOutcome.NOTHING, outcome.measurement(false))
        ends("alert", showing = false)
    }

    @Test fun `a failed group lookup adds nothing to a named message`() {
        outcome.answer(pending, named = true)
        groups(incomplete, named = false)
        ends()
    }

    @Test fun `a generic alert for an unread community outlasts a named group mention`() {
        outcome.answer(pending + incomplete, named = false)
        groups(nothing, named = true)
        ends("alert")
    }

    @Test fun `a wake that joins the group lookup decides for itself`() {
        outcome.answer(pending, named = false)
        outcome.restart()
        groups(incomplete, named = false)
        outcome.answer(nothing, named = false)
        ends()
    }

    @Test fun `an overtaken group lookup says nothing of the later wake`() {
        outcome.answer(pending, named = false)
        val first = outcome.answers
        outcome.restart()
        outcome.answer(pending, named = false)
        outcome.groups(nothing, named = false, follows = first)
        ends("alert")
    }

    @Test fun `answers with no group mention pending end as before`() {
        outcome.answer(nothing, named = false)
        ends()
        outcome.restart()
        outcome.answer(mapOf("relayBusy" to true), named = true)
        ends("silent")
        outcome.restart()
        notifier.calls.clear()
        outcome.answer(incomplete, named = false)
        ends("alert")
        outcome.restart()
        notifier.calls.clear()
        ends("alert")
    }
}
