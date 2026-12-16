package com.graftedsoftware.sunshine

import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Rect
import android.net.ConnectivityManager
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.Toast
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.util.concurrent.Executor

/**
 * Monitoring: every interval a screenshot (`takeScreenshot`, Android 11+), the text on screen and the browser's address
 * bar go to the Rust scanner (`Native.scan`), the same one Windows runs. It only looks: it never taps, types or changes
 * anything. The warning goes up as an accessibility overlay (`Warning`).
 */
class MonitorService : AccessibilityService() {
    private val thread = HandlerThread("scan").apply { start() }
    private val handler = Handler(thread.looper)
    private val onHandler = Executor { handler.post(it) }
    private lateinit var warning: Warning
    private var buffer: ByteBuffer? = null
    private var running = false

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> handler.post {
                    handler.removeCallbacks(capture)
                    Native.monitor("screen-off", "")
                }
                // On when unlocked (USER_PRESENT), or lit with no lock screen to get past.
                Intent.ACTION_USER_PRESENT, Intent.ACTION_SCREEN_ON -> schedule(0)
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        warning = Warning(this)
        running = true
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        // Exported: on Android 12 and older a not-exported receiver is registered behind a permission the system's
        // own broadcasts don't carry, so USER_PRESENT never arrived and scanning stayed off after the first lock. Only
        // the system can send these three actions.
        ContextCompat.registerReceiver(this, screen, filter, ContextCompat.RECEIVER_EXPORTED)
        handler.post {
            Native.monitor("on", "")
            schedule(0)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    override fun onUnbind(intent: Intent?): Boolean {
        stopMonitoring()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        stopMonitoring()
        thread.quitSafely()
        super.onDestroy()
    }

    /** Turned off in Settings: partners are told (`Native.monitor("off")` blocks for the network, so not here). */
    private fun stopMonitoring() {
        if (!running) return
        running = false
        runCatching { unregisterReceiver(screen) }
        handler.removeCallbacksAndMessages(null)
        Thread { Native.monitor("off", "") }.start()
        warning.hide()
    }

    private fun schedule(delayMs: Long) {
        if (!running) return
        handler.removeCallbacks(capture)
        handler.postDelayed(capture, delayMs)
    }

    private fun powerSave(): Boolean = getSystemService(PowerManager::class.java)?.isPowerSaveMode == true

    private val capture = Runnable {
        if (!running) return@Runnable
        val power = getSystemService(PowerManager::class.java)
        val locked = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
        if (power?.isInteractive != true) {
            // Nothing to see until the screen is on again; the receiver starts again then.
            Native.monitor("screen-off", "")
            return@Runnable
        }
        if (locked) {
            // Lit but locked: look again shortly, so a missed unlock broadcast can't leave scanning off.
            Native.monitor("screen-off", "")
            schedule(LOCKED_RECHECK_MS)
            return@Runnable
        }
        metered(this)
        val plan = JSONObject(Native.monitor("plan", if (powerSave()) "1" else "0"))
        if (plan.optBoolean("signInLost")) warning.signedOut()
        if (!plan.optBoolean("scan")) {
            schedule(plan.optLong("delayMs", 5000))
            return@Runnable
        }
        takeScreenshot(Display.DEFAULT_DISPLAY, onHandler, object : TakeScreenshotCallback {
            override fun onSuccess(shot: ScreenshotResult) {
                val bitmap = runCatching {
                    shot.hardwareBuffer.use { hw ->
                        val wrapped = Bitmap.wrapHardwareBuffer(hw, shot.colorSpace)
                        val copy = wrapped?.copy(Bitmap.Config.ARGB_8888, false)
                        wrapped?.recycle()
                        copy
                    }
                }.getOrNull()
                if (bitmap == null) {
                    scan(null, 0, 0, 0)
                    return
                }
                val bytes = bitmap.rowBytes * bitmap.height
                val buf = buffer?.takeIf { it.capacity() >= bytes } ?: ByteBuffer.allocateDirect(bytes).also { buffer = it }
                buf.clear()
                bitmap.copyPixelsToBuffer(buf)
                scan(buf, bitmap.width, bitmap.height, bitmap.rowBytes)
                bitmap.recycle()
            }

            override fun onFailure(code: Int) {
                when (code) {
                    // Asked too soon after the last one (Android allows about one a second): try again shortly.
                    ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> schedule(1000)
                    // A secure window (an incognito tab, a banking app) or no access: the screen can't be seen.
                    else -> scan(null, 0, 0, 0)
                }
            }
        })
    }

    /** One tick in Rust, on this thread; then the warning or notice, and the next screenshot. */
    private fun scan(pixels: ByteBuffer?, width: Int, height: Int, rowBytes: Int) {
        val out = JSONObject(Native.scan(pixels, width, height, rowBytes, window().toString()))
        if (!out.isNull("warn")) {
            val test = out.optBoolean("warn")
            warning.show(test)
        } else if (out.optBoolean("review")) {
            warning.notice()
        }
        schedule(out.optLong("delayMs", 5000))
    }

    /** What's in front and the text on screen, as `monitor::Info`. Matched and dropped by the scanner, never kept. */
    private fun window(): JSONObject {
        val metrics = resources.displayMetrics
        val info = JSONObject()
            .put("width", metrics.widthPixels)
            .put("height", metrics.heightPixels)
            .put("powerSave", powerSave())
        val all = runCatching { windows }.getOrNull().orEmpty()
        val apps = all.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
        val front = apps.firstOrNull { it.isActive } ?: apps.firstOrNull()
        val root = front?.root ?: rootInActiveWindow
        val app = root?.packageName?.toString().orEmpty()
        info.put("title", front?.title?.toString().orEmpty()).put("app", app)
        if (root != null) address(root, app)?.let { info.put("address", it) }
        val lines = JSONArray()
        var chars = 0
        for (w in apps) {
            val r = w.root ?: continue
            chars = text(r, lines, chars)
        }
        return info.put("lines", lines)
    }

    /** The visible text of a window, breadth first, with where each line starts; capped so a huge page stays cheap. */
    private fun text(root: AccessibilityNodeInfo, out: JSONArray, start: Int): Int {
        var chars = start
        val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
        var seen = 0
        val bounds = Rect()
        while (queue.isNotEmpty() && seen < MAX_NODES && chars < MAX_CHARS) {
            val node = queue.removeFirst()
            seen++
            if (!node.isVisibleToUser) continue
            val t = node.text?.toString()?.trim().orEmpty()
            if (t.isNotEmpty()) {
                node.getBoundsInScreen(bounds)
                out.put(JSONArray().put(t.take(500)).put(bounds.left).put(bounds.top))
                chars += t.length
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let { queue.add(it) }
        }
        return chars
    }

    /** The address bar of a browser Sunshine knows, by its view id. */
    private fun address(root: AccessibilityNodeInfo, app: String): String? {
        val ids = BROWSERS[app] ?: return null
        for (id in ids) {
            val node = root.findAccessibilityNodeInfosByViewId("$app:id/$id").firstOrNull() ?: continue
            val t = node.text?.toString()?.trim()
            if (!t.isNullOrEmpty()) return t.take(300)
        }
        return null
    }

    companion object {
        private const val LOCKED_RECHECK_MS = 2_000L
        private const val MAX_NODES = 3000
        private const val MAX_CHARS = 20_000

        /** Address bar view ids by browser package. A browser not here is still scanned; its events say the app. */
        private val BROWSERS: Map<String, List<String>> = mapOf(
            "com.android.chrome" to listOf("url_bar"),
            "com.chrome.beta" to listOf("url_bar"),
            "com.chrome.dev" to listOf("url_bar"),
            "com.chrome.canary" to listOf("url_bar"),
            "com.brave.browser" to listOf("url_bar"),
            "com.microsoft.emmx" to listOf("url_bar"),
            "com.vivaldi.browser" to listOf("url_bar"),
            "com.kiwibrowser.browser" to listOf("url_bar"),
            "org.mozilla.firefox" to listOf("mozac_browser_toolbar_url_view", "url_bar_title"),
            "org.mozilla.firefox_beta" to listOf("mozac_browser_toolbar_url_view", "url_bar_title"),
            "org.mozilla.focus" to listOf("mozac_browser_toolbar_url_view", "display_url"),
            "com.sec.android.app.sbrowser" to listOf("location_bar_edit_text"),
            "com.opera.browser" to listOf("url_field"),
            "com.opera.mini.native" to listOf("url_field"),
            "com.duckduckgo.mobile.android" to listOf("omnibarTextInput"),
        )

        /** Tells the library whether the connection is metered, so model downloads wait for Wi-Fi. */
        fun metered(context: Context) {
            val cm = context.getSystemService(ConnectivityManager::class.java) ?: return
            Native.monitor("metered", if (cm.isActiveNetworkMetered) "1" else "0")
        }
    }
}

/**
 * "Get this content off your screen", the iOS warning's copy, over whatever is on screen; and the gentler "Sunshine saw
 * something concerning" for a new review-level event, as Windows shows both. Generic text only.
 */
class Warning(private val service: AccessibilityService) {
    private val main = Handler(service.mainLooper)
    private var view: android.view.View? = null
    private val hide = Runnable { hide() }

    @SuppressLint("InflateParams")
    fun show(test: Boolean) = main.post {
        val wm = service.getSystemService(android.view.WindowManager::class.java) ?: return@post
        val body = if (test) "Test mode" else "Your partners have been alerted."
        val existing = view
        if (existing != null) {
            existing.findViewById<android.widget.TextView>(R.id.warning_body)?.text = body
        } else {
            val v = android.view.LayoutInflater.from(service).inflate(R.layout.warning, null)
            v.findViewById<android.widget.TextView>(R.id.warning_body).text = body
            v.findViewById<android.view.View>(R.id.warning_ok).setOnClickListener { hide() }
            val lp = android.view.WindowManager.LayoutParams(
                android.view.WindowManager.LayoutParams.MATCH_PARENT,
                android.view.WindowManager.LayoutParams.WRAP_CONTENT,
                android.view.WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                android.graphics.PixelFormat.TRANSLUCENT,
            ).apply { gravity = android.view.Gravity.CENTER }
            runCatching { wm.addView(v, lp) }.onSuccess { view = v }
        }
        main.removeCallbacks(hide)
        main.postDelayed(hide, SHOW_MS)
    }

    fun notice() = main.post {
        Toast.makeText(service, "Sunshine saw something concerning. It will be in your next report.", Toast.LENGTH_LONG).show()
    }

    /** "Sunshine is signed out" (Dec 16): the token was refused. Opens Sunshine, which is on Sign in. */
    fun signedOut() = main.post {
        Toast.makeText(service, "Sunshine is signed out. Sign in again to keep monitoring on.", Toast.LENGTH_LONG).show()
        runCatching {
            service.startActivity(
                android.content.Intent(service, MainActivity::class.java).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }

    fun hide() = main.post {
        val v = view ?: return@post
        view = null
        runCatching { service.getSystemService(android.view.WindowManager::class.java)?.removeView(v) }
    }

    companion object {
        /** Up again on the next urgent scan while the content stays. */
        private const val SHOW_MS = 10_000L
    }
}
