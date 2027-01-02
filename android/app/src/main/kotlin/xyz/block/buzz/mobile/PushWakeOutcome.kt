package xyz.block.buzz.mobile

/** The generic notification, as a wake shows and clears it (see [WakeNotifier]). */
internal interface GenericNotifier {
    fun postGeneric(silent: Boolean = false, lost: Boolean = false)
    fun cancelGeneric()
    fun keepGeneric(shownThisWake: Boolean, silent: Boolean): Boolean
}

/**
 * Decides from a wake's answers whether its generic notification shows. Named
 * notifications are posted before each answer comes here. Not thread safe: the
 * handler calls it on the main thread.
 */
internal class PushWakeOutcome(private val notifier: GenericNotifier) {
    var answered = false
        private set
    var genericShown = false
        private set

    /**
     * Whether the answer named nothing and left a group mention pending, so
     * what the wake was for is not known yet.
     */
    private var undetermined = false

    // All wakes sharing the engine get the run's final decision. A named
    // notification already posted still counts if another wake joins.
    private var posted = false
    private var reason = WakeOutcome.NOT_QUERIED

    fun measurement(watchdog: Boolean): WakeOutcome = when {
        posted -> WakeOutcome.SHOWN
        watchdog && (!answered || undetermined) -> WakeOutcome.EXPIRED
        !answered || undetermined || genericShown -> reason
        else -> WakeOutcome.NOTHING
    }

    private fun fallback(map: Map<*, *>): WakeOutcome =
        if (map["unreported"] == true || map["unshowable"] == true) WakeOutcome.UNSHOWABLE
        else WakeOutcome.fallback(map)

    /** Counts the answers, so a group lookup is matched to the one it follows. */
    var answers = 0
        private set

    /** A new wake joined after the last one was answered. */
    fun restart() {
        reason = WakeOutcome.NOT_QUERIED
        answered = false
        genericShown = false
        undetermined = false
    }

    /** The answer to the wake. [named] says it posted notifications. */
    fun answer(map: Map<*, *>, named: Boolean) {
        answered = true
        posted = posted || named
        reason = fallback(map)
        answers++
        undetermined = false
        when {
            // A message claimed but never returned can't be named, and no
            // later wake finds it, so the generic notification stands in
            // for it, beside any named ones, until the user clears it.
            map["unreported"] == true -> keepGeneric(named)
            !named && map["incomplete"] == true -> showGeneric()
            // A busy relay turned a community away, so it may have a
            // message no named notification covers. The generic stays,
            // silently, until a later wake reads that community.
            map["relayBusy"] == true -> showGeneric(silent = true)
            // One already up waits for the group mention with it, so it is
            // never cleared only to sound again.
            !named && map["groupsPending"] == true -> undetermined = true
            else -> removeGeneric()
        }
    }

    /**
     * The answer to the lookup for the group mentions left pending. A generic
     * notification the wake's own answer left stays: it stands for a community
     * no group mention says anything about. [follows] is the count of [answers]
     * when the lookup was asked for: one that a later answer overtook can't say
     * what the later wake was for.
     */
    fun groups(map: Map<*, *>, named: Boolean, follows: Int) {
        posted = posted || named
        if (map["unreported"] == true || (undetermined && follows == answers)) {
            reason = fallback(map)
        }
        if (map["unreported"] == true) {
            undetermined = false
            keepGeneric(named)
        } else if (undetermined && follows == answers && (named || map["incomplete"] != true)) {
            undetermined = false
            removeGeneric()
        }
    }

    /** The wake failed, or its answer can't be read. */
    fun failed() {
        reason = WakeOutcome.NOT_QUERIED
        answered = true
        showGeneric()
    }

    /**
     * Nothing more will be answered. A wake with no answer at all (watchdog,
     * failed engine), or that named nothing and never learned what it was for,
     * must not be silent.
     */
    fun finish() {
        if (!answered || undetermined) showGeneric()
    }

    fun showGeneric(silent: Boolean = false) {
        if (genericShown) return
        genericShown = true
        notifier.postGeneric(silent)
    }

    private fun keepGeneric(named: Boolean) {
        if (notifier.keepGeneric(genericShown, silent = genericShown || named)) genericShown = true
    }

    /** Also clears the generic notification an earlier run left behind. */
    private fun removeGeneric() {
        genericShown = false
        notifier.cancelGeneric()
    }
}
