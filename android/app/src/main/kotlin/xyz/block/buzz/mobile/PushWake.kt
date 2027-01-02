package xyz.block.buzz.mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Turns a push wake into notifications.
 *
 * A wake carries nothing about any message. When the app is in the foreground
 * the handler does nothing, since the running app already shows new messages.
 * Otherwise it starts the app's Dart code in a background engine, which reads
 * the relays and answers with every message worth a notification, and posts
 * them directly: the category, and so the channel the user may have silenced,
 * is known only after the fetch.
 *
 * If nothing has been posted after [GENERIC_AFTER_MS] the handler posts a
 * generic notification in the "Other" channel, which the result then replaces
 * silently, or removes when it finds nothing. It stays, beside any named ones,
 * when the result reports a message it lost track of. A watchdog ends the work
 * at [WATCHDOG_MS] whatever Dart does, inside the time FCM gives a handler, and
 * leaves the generic notification when no result came.
 *
 * An answer never waits for a group mention that is still being looked for. It
 * says one may be pending, and the handler asks for those apart, so a slow group
 * lookup costs only the group mention. When neither names a message and the
 * group lookup failed, the wake ends with the generic notification.
 *
 * One run exists per process. A wake that arrives while it runs is passed to
 * the Dart code, which folds it into the run in progress.
 */
internal object PushWake {
    private const val TAG = "BuzzPushWake"
    const val GENERIC_AFTER_MS = 2_000L
    const val WATCHDOG_MS = 8_000L

    /**
     * Watchdog time held back from Dart's lookup: its claim grace, the answer's
     * trip back and posting. A slow engine start then shortens the lookup
     * instead of letting the watchdog end it after messages were recorded as
     * shown but before they were posted.
     */
    const val RESULT_RESERVE_MS = 1_000L

    /** The least lookup time worth asking for pending group mentions with. */
    private const val MIN_GROUPS_MS = 1_000L
    private const val ENTRYPOINT = "androidPushWakeMain"
    private const val CHANNEL = "buzz/push_wake"

    private val main = Handler(Looper.getMainLooper())

    // Main thread only.
    private var run: Run? = null

    /**
     * Handles a wake and returns when it is handled, so the process stays
     * alive for it. Call it off the main thread, as FCM does.
     */
    fun handle(context: Context) {
        check(Looper.myLooper() != Looper.getMainLooper()) { "Handle a wake off the main thread" }
        val app = context.applicationContext
        val handled = Wake()
        main.post { begin(app, handled) }
        // The watchdog ends the run; the extra time covers only its own posting.
        handled.done.await(WATCHDOG_MS + 2_000, TimeUnit.MILLISECONDS)
    }

    private class Wake {
        val receivedAt = System.currentTimeMillis()
        val started = SystemClock.elapsedRealtime()
        val done = CountDownLatch(1)
    }

    private fun begin(context: Context, handled: Wake) {
        // Declined permission costs nothing else: nothing is fetched, the
        // app's own record of what it showed stays bounded, and a later grant
        // sees new messages.
        val foreground = ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
        // A confirmed age restriction skips the wake the same way, and also
        // keeps a run already going from posting (see WakeNotifier). The log
        // leaves it out: the system log must not reveal the age decision.
        if (foreground || AgeRestriction.isRestricted || !NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            Log.i(TAG, "wake ignored foreground=$foreground")
            handled.done.countDown()
            return
        }
        val current = run
        if (current != null) {
            current.join(handled)
            return
        }
        Run(context).also {
            run = it
            it.join(handled)
            it.start()
        }
    }

    private class Run(private val context: Context) {
        private var startedAt = SystemClock.elapsedRealtime()
        private val notifier = WakeNotifier(context)
        private val outcome = PushWakeOutcome(notifier)
        private val waiting = mutableListOf<Wake>()
        private var engine: FlutterEngine? = null
        private var channel: MethodChannel? = null
        private var ready = false
        private var wakeQueued = true
        private var outstanding = 0
        private var finished = false
        // Uptime the generic notification is scheduled for; Dart is told the
        // time left until this same instant.
        private var genericAt = 0L
        private val genericCheck = Runnable {
            if (!outcome.answered) {
                log("generic_after_${GENERIC_AFTER_MS}ms")
                outcome.showGeneric()
            }
        }
        private val watchdog = Runnable { finish("watchdog") }

        private fun log(stage: String) =
            Log.i(TAG, "stage=$stage t=${SystemClock.elapsedRealtime() - startedAt}ms")

        fun join(wake: Wake) {
            waiting += wake
            // Only group mentions are left to find, so this wake is a new one,
            // with its own time and its own generic notification.
            if (ready && outcome.answered) {
                main.removeCallbacks(genericCheck)
                main.removeCallbacks(watchdog)
                outcome.restart()
                startedAt = SystemClock.elapsedRealtime()
                schedule()
            }
            // Wakes before Dart is ready are covered by its first pass.
            if (ready) requestWake()
        }

        fun start() {
            log("wake")
            notifier.createChannels()
            schedule()
            try {
                val engine = FlutterEngine(context).also { engine = it }
                log("engine_created")
                channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
                    it.setMethodCallHandler { call, result ->
                        when (call.method) {
                            "ready" -> {
                                log("dart_ready")
                                ready = true
                                if (wakeQueued) {
                                    wakeQueued = false
                                    requestWake()
                                }
                                result.success(null)
                            }
                            else -> result.notImplemented()
                        }
                    }
                }
                engine.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(
                        FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                        ENTRYPOINT,
                    ),
                )
            } catch (error: Exception) {
                Log.e(TAG, "background engine failed to start", error)
                finish("engine_failed")
            }
        }

        private fun schedule() {
            genericAt = SystemClock.uptimeMillis() + GENERIC_AFTER_MS
            main.postAtTime(genericCheck, genericAt)
            main.postDelayed(watchdog, WATCHDOG_MS)
        }

        private fun remaining() =
            WATCHDOG_MS - RESULT_RESERVE_MS - (SystemClock.elapsedRealtime() - startedAt)

        private fun requestWake() {
            outstanding++
            val arguments = mutableMapOf<String, Any>("remainingMillis" to remaining().coerceAtLeast(0))
            // Dart keeps its avatar read inside the time before the generic
            // notification, while one is still to come.
            if (!outcome.answered && !outcome.genericShown) {
                arguments["genericMillis"] = (genericAt - SystemClock.uptimeMillis()).coerceAtLeast(0)
            }
            channel!!.invokeMethod(
                "wake",
                arguments,
                object : MethodChannel.Result {
                    override fun success(result: Any?) = answer { handleResult(result) }
                    override fun error(code: String, message: String?, details: Any?) =
                        answer {
                            Log.w(TAG, "dart wake failed: $code $message")
                            outcome.failed()
                        }
                    override fun notImplemented() = error("not_implemented", null, null)
                },
            )
        }

        /**
         * Asks for the group mentions the last answer left pending. If this
         * fails, a later wake finds them, and [PushWakeOutcome.finish] shows
         * the generic notification when that answer named nothing either.
         */
        private fun requestGroups() {
            val remaining = remaining()
            if (remaining < MIN_GROUPS_MS) return
            outstanding++
            val follows = outcome.answers
            channel!!.invokeMethod(
                "wakeGroups",
                mapOf("remainingMillis" to remaining),
                object : MethodChannel.Result {
                    override fun success(result: Any?) = answer { handleGroups(result, follows) }
                    override fun error(code: String, message: String?, details: Any?) =
                        answer { Log.w(TAG, "dart group wake failed: $code $message") }
                    override fun notImplemented() = error("not_implemented", null, null)
                },
            )
        }

        private fun answer(handle: () -> Unit) {
            if (finished) return
            outstanding--
            try {
                handle()
            } catch (error: Exception) {
                // A result the handler can't read is a failed fetch, not a crash.
                Log.e(TAG, "unreadable wake result", error)
                outcome.failed()
            }
            if (outstanding == 0) finish("done")
        }

        private fun handleResult(result: Any?) {
            val map = result as? Map<*, *> ?: throw IllegalArgumentException("Not a wake result")
            if (map["joined"] == true) return
            log("dart_result")
            outcome.answer(map, named = post(map))
            if (map["groupsPending"] == true) requestGroups()
        }

        private fun handleGroups(result: Any?, follows: Int) {
            val map = result as? Map<*, *> ?: throw IllegalArgumentException("Not a wake result")
            log("dart_groups")
            outcome.groups(map, named = post(map), follows)
        }

        /** Posts the notifications of an answer and returns whether it had any. */
        private fun post(map: Map<*, *>): Boolean {
            val notifications = (map["notifications"] as List<*>).map { WakeNotification.fromDart(it) }
            if (notifications.isEmpty()) return false
            val avatars = (map["avatars"] as? Map<*, *>).orEmpty().entries.mapNotNull { (key, png) ->
                if (key is String && png is ByteArray) key to png else null
            }.toMap()
            notifier.postConversations(notifications, avatars, silent = outcome.genericShown)
            log("posted count=${notifications.size}")
            return true
        }

        private fun finish(why: String) {
            if (finished) return
            finished = true
            main.removeCallbacks(genericCheck)
            main.removeCallbacks(watchdog)
            outcome.finish()
            val ended = SystemClock.elapsedRealtime()
            if (!AgeRestriction.isRestricted && context.resources.getBoolean(R.bool.wake_reporting)) {
                val result = outcome.measurement(why == "watchdog")
                waiting.forEach {
                    WakeOutcomes.enqueue(context, it.receivedAt, ended - it.started, result)
                }
            }
            engine?.destroy()
            engine = null
            run = null
            waiting.forEach { it.done.countDown() }
            log("finished_$why")
        }
    }
}
