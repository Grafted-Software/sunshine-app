package com.graftedsoftware.sunshine

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.window.OnBackInvokedDispatcher
import android.view.ViewGroup
import android.widget.FrameLayout
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.webkit.WebViewAssetLoader
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.util.concurrent.Executors

/**
 * The settings page: `windows/ui` (copied into the assets at build time) in a WebView, with `android.js` loaded
 * first so its `fetch("/api/…")` calls go to the Rust agent instead of the Windows agent's pipe.
 */
class MainActivity : Activity() {
    private lateinit var web: WebView
    private val pool = Executors.newFixedThreadPool(4)

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        web = WebView(this)
        web.settings.javaScriptEnabled = true
        web.settings.allowFileAccess = false
        web.settings.allowContentAccess = false
        web.addJavascriptInterface(Bridge(), "SunshineNative")
        val assets = WebViewAssetLoader.Builder()
            .addPathHandler("/assets/", PageHandler(WebViewAssetLoader.AssetsPathHandler(this)))
            .build()
        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                assets.shouldInterceptRequest(request.url)

            // Anything outside the app (a partner's help link, the privacy page) opens in the browser.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (request.url.host == ORIGIN_HOST) return false
                openExternal(request.url)
                return true
            }
        }
        // Edge to edge on every version (Android 15+ enforces it): pad the page by the system bars and keyboard.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // WebView ignores its own padding for page content, so a frame around it takes the insets.
        val frame = FrameLayout(this)
        frame.addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        ViewCompat.setOnApplyWindowInsetsListener(frame) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        setContentView(frame)
        web.loadUrl("https://$ORIGIN_HOST/assets/index.html")
        // Android 13+ (and always from Android 16 at this target): back comes through the dispatcher.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        }
        handleAuth(intent)
    }

    /** Back is the page's back while it has one; on Home, Sunshine goes to the background (it keeps running). */
    private fun back() {
        web.evaluateJavascript(BACK_JS) { handled ->
            if (handled != "true") moveTaskToBack(true)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleAuth(intent)
    }

    override fun onResume() {
        super.onResume()
        Native.event("foreground")
    }

    /** The server's `sunshine://auth?code=…` redirect, back from the Custom Tab. The page is asked to look at once. */
    private fun handleAuth(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme != "sunshine" || uri.host != "auth") return
        setIntent(Intent(this, MainActivity::class.java))
        val body = JSONObject().put("url", uri.toString()).toString()
        pool.execute {
            Native.handle("POST", "/local/auth-callback", body)
            web.post { web.evaluateJavascript("typeof poll === 'function' && poll()", null) }
        }
    }

    @Deprecated("Android 11 and 12 only; later versions use the dispatcher above.")
    override fun onBackPressed() {
        back()
    }

    override fun onDestroy() {
        web.destroy()
        pool.shutdown()
        super.onDestroy()
    }

    private fun openExternal(uri: Uri) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, uri))
        } catch (_: Exception) {
        }
    }

    private fun openSignIn(url: String) {
        runOnUiThread {
            try {
                CustomTabsIntent.Builder().setShowTitle(true).build().launchUrl(this, Uri.parse(url))
            } catch (_: Exception) {
                openExternal(Uri.parse(url))
            }
        }
    }

    /** `window.SunshineNative`: `android.js` calls `call`, and gets the answer back through `__sunshineReply`. */
    inner class Bridge {
        @JavascriptInterface
        fun call(id: Int, method: String, path: String, body: String?) {
            pool.execute {
                val reply = Native.handle(method, path, body)
                if (method == "POST" && path == "/local/signin/browser") {
                    val url = JSONObject(reply).optJSONObject("body")?.optString("url").orEmpty()
                    if (url.startsWith("https://") || url.startsWith("http://")) openSignIn(url)
                }
                val js = "window.__sunshineReply($id, ${JSONObject.quote(reply)})"
                web.post { web.evaluateJavascript(js, null) }
            }
        }

        /** One of the phone's settings screens: `accessibility`, or `app-info` (where restricted settings are allowed). */
        @JavascriptInterface
        fun open(which: String) {
            val intent = when (which) {
                "accessibility" -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                "app-info" -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                else -> return
            }
            runOnUiThread { runCatching { startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } }
        }
    }

    /** Serves the assets, with `android.js` put in front of `app.js` in `index.html`. */
    private class PageHandler(private val inner: WebViewAssetLoader.PathHandler) : WebViewAssetLoader.PathHandler {
        override fun handle(path: String): WebResourceResponse? {
            val r = inner.handle(path) ?: return null
            if (path != "index.html") return r
            val html = r.data.bufferedReader().use { it.readText() }
                .replace("<script src=\"app.js\" defer></script>",
                    "<script src=\"android.js\"></script>\n  <script src=\"app.js\" defer></script>")
            return WebResourceResponse("text/html", "utf-8", ByteArrayInputStream(html.toByteArray()))
        }
    }

    companion object {
        const val ORIGIN_HOST = "appassets.androidplatform.net"
        private const val BACK_JS =
            "(function(){try{if(ui.status&&ui.status.signedIn&&ui.status.onboardingComplete&&ui.stack.length>1){pop();return true}}catch(e){}return false})()"
    }
}
