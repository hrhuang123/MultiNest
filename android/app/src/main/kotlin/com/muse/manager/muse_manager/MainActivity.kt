package com.muse.manager.muse_manager

import android.annotation.SuppressLint
import android.app.Activity
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.system.Os
import android.text.TextUtils
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.webkit.*
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

private const val CHANNEL = "muse/browser"
private const val FILE_CHOOSER_REQUEST = 1001
private const val MAX_TRACKED_HOSTS = 32

private val visitedHostsByProfile = ConcurrentHashMap<String, MutableSet<String>>()

private fun recordProfileHost(profile: String, rawUrl: String?) {
    if (rawUrl.isNullOrBlank()) return
    val uri = runCatching { Uri.parse(rawUrl) }.getOrNull() ?: return
    if (uri.scheme?.lowercase() != "https") return
    val host = uri.host?.lowercase()?.trim() ?: return
    if (host.isEmpty()) return
    val set = visitedHostsByProfile.computeIfAbsent(profile) { ConcurrentHashMap.newKeySet() }
    if (set.size < MAX_TRACKED_HOSTS) set.add(host)
}

private const val READ_LOCAL_STORAGE_JS =
    "(function(){try{var o={};var n=window.localStorage.length;for(var i=0;i<n;i++){var k=window.localStorage.key(i);if(k!==null){var v=window.localStorage.getItem(k);if(typeof v==='string'&&v.length<=131072){o[k]=v;}}}return JSON.stringify({origin:window.location.origin,entries:o});}catch(_){return null;}})();"

private fun parseEvalStorageResult(raw: String?): Pair<String, Map<String, String>>? {
    if (raw.isNullOrBlank() || raw == "null") return null
    val unwrapped = runCatching { JSONTokener(raw).nextValue() }.getOrNull()
    val jsonText = unwrapped as? String ?: return null
    val obj = runCatching { JSONObject(jsonText) }.getOrNull() ?: return null
    val origin = obj.optString("origin", "")
    if (!origin.startsWith("https://")) return null
    val entriesObj = obj.optJSONObject("entries") ?: return null
    val map = linkedMapOf<String, String>()
    val keys = entriesObj.keys()
    while (keys.hasNext()) {
        val k = keys.next()
        val v = entriesObj.optString(k, "")
        map[k] = v
    }
    return origin to map
}

private fun originOfUrl(raw: String?): String? {
    if (raw.isNullOrBlank()) return null
    val uri = runCatching { Uri.parse(raw) }.getOrNull() ?: return null
    if (uri.scheme?.lowercase() != "https") return null
    val host = uri.host?.lowercase() ?: return null
    if (host.isEmpty()) return null
    return if (uri.port > 0) "https://$host:${uri.port}" else "https://$host"
}

internal fun sanitizeWebViewUserAgent(raw: String): String = raw
    .replace(Regex(";\\s*wv\\)"), ")")
    .replace(Regex("\\bVersion/\\d+\\.\\d+\\s+"), "")

internal fun desktopWebViewUserAgent(raw: String): String {
    val chrome = Regex("Chrome/[\\d.]+").find(raw)?.value ?: "Chrome/131.0.0.0"
    return "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) $chrome Safari/537.36"
}

internal fun resolveMimeTypes(acceptTypes: Array<String>?): List<String> {
    if (acceptTypes.isNullOrEmpty()) return emptyList()
    val resolved = linkedSetOf<String>()
    for (raw in acceptTypes) {
        for (part in raw.split(',')) {
            val token = part.trim().lowercase()
            if (token.isEmpty()) continue
            if (token == "*/*") return emptyList()
            if ('/' in token) {
                resolved.add(token)
            } else if (token.startsWith('.') && token.length > 1) {
                val mime = MimeTypeMap.getSingleton()
                    .getMimeTypeFromExtension(token.substring(1))
                    ?: return emptyList()
                resolved.add(mime)
            } else {
                return emptyList()
            }
        }
    }
    return resolved.toList()
}

class MainActivity : FlutterActivity() {
    private var uploadCallback: ValueCallback<Array<Uri>>? = null
    private var uploadOwner: Any? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "support") {
                result.success(filesDir.absolutePath)
            } else if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                result.error("unsupported", "请更新 Android 系统 WebView 以支持账号隔离。", null)
            } else when (call.method) {
                "check" -> result.success(null)
                "delete" -> try {
                    val id = call.arguments as String
                    visitedHostsByProfile.remove(id)
                    ProfileStore.getInstance().deleteProfile(id)
                    result.success(null)
                } catch (e: IllegalStateException) {
                    result.error("busy", "浏览器仍在使用此账号。", null)
                }
                "hasSession" -> {
                    val args = call.arguments as? Map<*, *>
                    val id = args?.get("accountId") as? String
                    val urls = (args?.get("urls") as? List<*>)?.filterIsInstance<String>().orEmpty()
                    if (id.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        val cm = runCatching { ProfileStore.getInstance().getProfile(id)?.cookieManager }.getOrNull()
                        if (cm == null) {
                            result.success(false)
                        } else {
                            val allUrls = linkedSetOf<String>().apply {
                                addAll(urls)
                                visitedHostsByProfile[id]?.forEach { add("https://$it/") }
                            }
                            val found = allUrls.any { u ->
                                !runCatching { cm.getCookie(u) }.getOrNull().isNullOrBlank()
                            }
                            result.success(found)
                        }
                    }
                }
                "exportCookies" -> {
                    val args = call.arguments as? Map<*, *>
                    val id = args?.get("accountId") as? String
                    val urls = (args?.get("urls") as? List<*>)?.filterIsInstance<String>().orEmpty()
                    if (id.isNullOrBlank()) {
                        result.success(emptyList<Map<String, Any>>())
                    } else {
                        val cm = runCatching { ProfileStore.getInstance().getProfile(id)?.cookieManager }.getOrNull()
                        if (cm == null) {
                            result.success(emptyList<Map<String, Any>>())
                        } else {
                            val allUrls = linkedSetOf<String>().apply {
                                addAll(urls)
                                visitedHostsByProfile[id]?.forEach { add("https://$it/") }
                            }
                            val seen = linkedSetOf<String>()
                            val out = mutableListOf<Map<String, Any>>()
                            for (rawUrl in allUrls) {
                                val host = runCatching { Uri.parse(rawUrl).host?.lowercase() }.getOrNull()
                                if (host.isNullOrBlank()) continue
                                val header = runCatching { cm.getCookie(rawUrl) }.getOrNull()
                                if (header.isNullOrBlank()) continue
                                for (part in header.split(';')) {
                                    val trimmed = part.trim()
                                    val eq = trimmed.indexOf('=')
                                    if (eq <= 0) continue
                                    val name = trimmed.substring(0, eq).trim()
                                    val value = trimmed.substring(eq + 1).trim()
                                    if (name.isEmpty()) continue
                                    if (!seen.add("$host|$name")) continue
                                    out.add(
                                        mapOf(
                                            "name" to name,
                                            "value" to value,
                                            "domain" to host,
                                            "path" to "/",
                                            "secure" to true,
                                            "httpOnly" to false,
                                        )
                                    )
                                }
                            }
                            result.success(out)
                        }
                    }
                }
                "importCookies" -> {
                    val args = call.arguments as? Map<*, *>
                    val id = args?.get("accountId") as? String
                    val rawList = (args?.get("cookies") as? List<*>)?.filterIsInstance<Map<*, *>>().orEmpty()
                    if (id.isNullOrBlank()) {
                        result.error("invalid", "账号标识无效", null)
                    } else if (rawList.isEmpty()) {
                        result.success(0)
                    } else {
                        val cm = runCatching {
                            ProfileStore.getInstance().getOrCreateProfile(id).cookieManager
                        }.getOrNull()
                        if (cm == null) {
                            result.error("unavailable", "无法打开账号 Cookie 存储", null)
                        } else {
                            cm.setAcceptCookie(true)
                            val items = rawList.mapNotNull { row ->
                                val url = row["url"] as? String
                                val header = row["header"] as? String
                                if (url.isNullOrBlank() || header.isNullOrBlank()) null else (url to header)
                            }
                            if (items.isEmpty()) {
                                result.success(0)
                            } else {
                                val remaining = AtomicInteger(items.size)
                                val written = AtomicInteger(0)
                                for ((url, header) in items) {
                                    cm.setCookie(url, header) { ok ->
                                        if (ok) written.incrementAndGet()
                                        if (remaining.decrementAndGet() == 0) {
                                            cm.flush()
                                            runOnUiThread { result.success(written.get()) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                "exportLocalStorageOffscreen" -> {
                    val args = call.arguments as? Map<*, *>
                    val id = args?.get("accountId") as? String
                    val origins = (args?.get("origins") as? List<*>)?.filterIsInstance<String>().orEmpty()
                        .filter { it.startsWith("https://") }
                    val profileExists = !id.isNullOrBlank() &&
                        runCatching { ProfileStore.getInstance().getProfile(id) != null }.getOrDefault(false)
                    if (!profileExists || origins.isEmpty()) {
                        result.success(emptyMap<String, Map<String, String>>())
                    } else {
                        exportAndroidStorageOffscreen(id!!, origins) { exported ->
                            result.success(exported)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            CHANNEL, object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView {
                    return MuseView(
                        context = context,
                        messenger = messenger,
                        id = id,
                        profile = args as String,
                        openChooser = ::openFileChooser,
                        cancelChooser = ::cancelFileChooser,
                    )
                }
            })
    }

    private fun openFileChooser(
        owner: Any,
        callback: ValueCallback<Array<Uri>>,
        params: WebChromeClient.FileChooserParams,
    ): Boolean {
        finishUpload(null)
        val primary = buildChooserIntent(params, Intent.ACTION_OPEN_DOCUMENT)
        val started = try {
            startActivityForResult(primary, FILE_CHOOSER_REQUEST)
            true
        } catch (_: ActivityNotFoundException) {
            try {
                val fallback = Intent.createChooser(
                    buildChooserIntent(params, Intent.ACTION_GET_CONTENT),
                    params.title,
                )
                startActivityForResult(fallback, FILE_CHOOSER_REQUEST)
                true
            } catch (_: ActivityNotFoundException) {
                false
            }
        }
        if (started) {
            uploadCallback = callback
            uploadOwner = owner
        }
        return started
    }

    private fun cancelFileChooser(owner: Any) {
        if (uploadOwner === owner) finishUpload(null)
    }

    private fun finishUpload(uris: Array<Uri>?) {
        val pending = uploadCallback
        uploadCallback = null
        uploadOwner = null
        pending?.onReceiveValue(uris)
    }

    private fun buildChooserIntent(
        params: WebChromeClient.FileChooserParams,
        action: String,
    ): Intent = Intent(action).apply {
        addCategory(Intent.CATEGORY_OPENABLE)
        val mimes = resolveMimeTypes(params.acceptTypes)
        if (mimes.size == 1) {
            type = mimes[0]
        } else {
            type = "*/*"
            if (mimes.size > 1) {
                putExtra(Intent.EXTRA_MIME_TYPES, mimes.toTypedArray())
            }
        }
        if (params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) {
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == FILE_CHOOSER_REQUEST) {
            finishUpload(extractResultUris(resultCode, data))
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        finishUpload(null)
        super.onDestroy()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun exportAndroidStorageOffscreen(
        profileId: String,
        origins: List<String>,
        onComplete: (Map<String, Map<String, String>>) -> Unit,
    ) {
        val mainHandler = Handler(Looper.getMainLooper())
        val queue = ArrayDeque(origins)
        val collected = linkedMapOf<String, Map<String, String>>()
        val themed = ContextThemeWrapper(this, android.R.style.Theme_Material_Light)
        val webView = WebView(themed)
        var finished = false
        var timeoutRunnable: Runnable? = null

        fun finish() {
            if (finished) return
            finished = true
            timeoutRunnable?.let(mainHandler::removeCallbacks)
            timeoutRunnable = null
            webView.webViewClient = WebViewClient()
            webView.stopLoading()
            webView.destroy()
            onComplete(collected)
        }

        lateinit var loadNext: () -> Unit
        fun captureAndContinue() {
            timeoutRunnable?.let(mainHandler::removeCallbacks)
            timeoutRunnable = null
            if (finished) return
            webView.evaluateJavascript(READ_LOCAL_STORAGE_JS) { raw ->
                if (finished) return@evaluateJavascript
                val parsed = parseEvalStorageResult(raw)
                if (parsed != null && parsed.second.isNotEmpty()) {
                    collected[parsed.first] = parsed.second
                }
                loadNext()
            }
        }

        loadNext = {
            timeoutRunnable?.let(mainHandler::removeCallbacks)
            timeoutRunnable = null
            if (!finished) {
                if (queue.isEmpty()) {
                    finish()
                } else {
                    val nextUrl = queue.removeFirst()
                    val r = Runnable { captureAndContinue() }
                    timeoutRunnable = r
                    mainHandler.postDelayed(r, 5000L)
                    webView.loadUrl(nextUrl)
                }
            }
        }

        runCatching {
            WebViewCompat.setProfile(webView, profileId)
            webView.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            }
            webView.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    return request.url.scheme?.lowercase() != "https"
                }

                override fun onPageFinished(view: WebView, url: String) {
                    captureAndContinue()
                }

                override fun onReceivedError(
                    view: WebView,
                    request: WebResourceRequest,
                    error: WebResourceError,
                ) {
                    if (request.isForMainFrame) loadNext()
                }
            }
            loadNext()
        }.onFailure {
            finish()
        }
    }

    private fun extractResultUris(resultCode: Int, data: Intent?): Array<Uri>? {
        if (resultCode != Activity.RESULT_OK || data == null) return null
        val candidates = linkedSetOf<Uri>()
        data.data?.let(candidates::add)
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let(candidates::add)
            }
        }
        val safe = candidates.filter(::isSafeUploadUri)
        return if (safe.isEmpty()) null else safe.toTypedArray()
    }

    // Block URIs resolving into our own sandbox so a malicious picker or page
    // cannot exfiltrate cookies or storage from another isolated profile.
    private fun isSafeUploadUri(uri: Uri): Boolean {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
        val authority = uri.authority ?: return false
        if (authority == packageName || authority.startsWith("$packageName.")) return false
        val privateDirs = buildSet {
            add(applicationInfo.dataDir)
            runCatching { add(File(applicationInfo.dataDir).canonicalPath) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                createDeviceProtectedStorageContext().dataDir?.let { dir ->
                    add(dir.path)
                    runCatching { add(dir.canonicalPath) }
                }
            }
        }
        return try {
            contentResolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                val pfd = afd.parcelFileDescriptor
                val link = try {
                    Os.readlink("/proc/self/fd/${pfd.fd}")
                } catch (_: Exception) {
                    return Os.fstat(pfd.fileDescriptor).st_uid != Os.getuid()
                }
                if (!link.startsWith("/")) return true
                val realPath = runCatching { File(link).canonicalPath }.getOrDefault(link)
                privateDirs.none { dir -> realPath == dir || realPath.startsWith("$dir/") }
            } ?: false
        } catch (_: Exception) {
            false
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class MuseView(
    context: Context,
    messenger: BinaryMessenger,
    id: Int,
    private val profile: String,
    private val openChooser: (Any, ValueCallback<Array<Uri>>, WebChromeClient.FileChooserParams) -> Boolean,
    private val cancelChooser: (Any) -> Unit,
) : PlatformView {
    private val channel = MethodChannel(messenger, "$CHANNEL/$id")
    private val themedContext = ContextThemeWrapper(context, android.R.style.Theme_Material_Light)
    private val container = FrameLayout(themedContext)
    private val browser = WebView(themedContext)
    private val defaultUserAgent = browser.settings.userAgentString
    private var popupOverlay: LinearLayout? = null
    private var popupHeaderBar: LinearLayout? = null
    private var popupTitleView: TextView? = null
    private var popupCloseView: TextView? = null
    private var popupBrowser: WebView? = null
    private var isDark = false
    private var isActive = true
    private var desktopMode = false
    private var failed = false
    private var scriptSite: String? = null
    private val pendingScriptHandlers = mutableMapOf<String, ScriptHandler>()
    private val fallbackPendingScripts = mutableMapOf<String, String>()

    private fun clearPendingStorageScripts() {
        for (handler in pendingScriptHandlers.values) {
            runCatching { handler.remove() }
        }
        pendingScriptHandlers.clear()
        fallbackPendingScripts.clear()
    }

    private fun setPendingLocalStorage(scripts: Map<String, String>) {
        clearPendingStorageScripts()
        if (scripts.isEmpty()) return
        val supportsDocStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        for ((origin, source) in scripts) {
            if (!origin.startsWith("https://")) continue
            if (supportsDocStart) {
                runCatching {
                    val handler = WebViewCompat.addDocumentStartJavaScript(browser, source, setOf(origin))
                    pendingScriptHandlers[origin] = handler
                }
            } else {
                fallbackPendingScripts[origin] = source
            }
        }
    }

    private fun setScriptSite(site: String?) {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            if (scriptSite == site) return
            if (scriptSite != null) WebViewCompat.removeWebMessageListener(browser, "multiNest")
            scriptSite = site
            if (site == null) return
            WebViewCompat.addWebMessageListener(browser, "multiNest", setOf(site)) { _, message, origin, main, reply ->
                if (main && origin.scheme == "https" && message.type == androidx.webkit.WebMessageCompat.TYPE_STRING) {
                    val body = message.data
                    if (body != null && body.length <= 2097152) {
                        channel.invokeMethod("scriptMessage", body, object : MethodChannel.Result {
                            override fun success(result: Any?) { reply.postMessage(result as? String ?: "{}") }
                            override fun error(code: String, msg: String?, details: Any?) { reply.postMessage("{}") }
                            override fun notImplemented() { reply.postMessage("{}") }
                        })
                    }
                }
            }
        }
    }


    init {
        configureWebView(browser, isPopup = false)
        container.addView(browser, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "scriptSite" -> setScriptSite(call.arguments as? String)
                "reloadScripts" -> browser.reload()
                "script" -> {
                    browser.evaluateJavascript(call.arguments as String) { result.success(it == "true") }
                    return@setMethodCallHandler
                }
                "readLocalStorage" -> {
                    browser.evaluateJavascript(READ_LOCAL_STORAGE_JS) { raw ->
                        val parsed = parseEvalStorageResult(raw)
                        if (parsed != null) {
                            result.success(mapOf("origin" to parsed.first, "entries" to parsed.second))
                        } else {
                            result.success(null)
                        }
                    }
                    return@setMethodCallHandler
                }
                "setPendingLocalStorage" -> {
                    val raw = call.arguments as? Map<*, *>
                    val scripts = linkedMapOf<String, String>()
                    raw?.forEach { (k, v) ->
                        if (k is String && v is String) scripts[k] = v
                    }
                    setPendingLocalStorage(scripts)
                }
                "appearance" -> {
                    isDark = call.arguments == "dark"
                    applyAppearance()
                }
                "active" -> {
                    val active = call.arguments as? Boolean ?: true
                    setActive(active)
                }
                "desktopMode" -> {
                    val enabled = call.arguments as? Boolean ?: false
                    setDesktopMode(enabled)
                }
                "home", "reload" -> {
                    val target = popupBrowser ?: browser
                    val raw = call.arguments as? String
                    if (call.method == "reload" && (raw == null || target.url == raw)) {
                        target.reload()
                        return@setMethodCallHandler result.success(null)
                    }
                    val url = Uri.parse(raw ?: "")
                    if (url.scheme != "https" || url.host.isNullOrBlank() || url.userInfo != null) {
                        return@setMethodCallHandler result.error("invalid", "网站地址无效", null)
                    }
                    closePopup()
                    browser.loadUrl(url.toString())
                }
                "back" -> {
                    val popup = popupBrowser
                    if (popup != null) {
                        if (popup.canGoBack()) popup.goBack() else closePopup()
                    } else if (browser.canGoBack()) {
                        browser.goBack()
                    }
                }
                "forward" -> {
                    val target = popupBrowser ?: browser
                    if (target.canGoForward()) target.goForward()
                }
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    private val visibleUrl: String?
        get() {
            val popupUrl = popupBrowser?.url
            if (popupUrl != null && Uri.parse(popupUrl).scheme?.lowercase() == "https") {
                return popupUrl
            }
            return browser.url
        }

    private fun reportHistory() {
        val target = popupBrowser ?: browser
        channel.invokeMethod("history", mapOf(
            "back" to (popupBrowser != null || target.canGoBack()),
            "forward" to target.canGoForward(),
            "url" to visibleUrl,
        ))
    }

    private fun configureWebView(view: WebView, isPopup: Boolean) {
        // Assign before touching settings or navigating. Never use the default profile.
        WebViewCompat.setProfile(view, profile)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(!isPopup)
            javaScriptCanOpenWindowsAutomatically = !isPopup
        }
        applyDesktopMode(view)
        view.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            enqueueDownload(url, userAgent, contentDisposition, mimeType)
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onShowFileChooser(
                webView: WebView,
                filePathCallback: ValueCallback<Array<Uri>>,
                fileChooserParams: FileChooserParams,
            ): Boolean = openChooser(this@MuseView, filePathCallback, fileChooserParams)

            override fun onCreateWindow(
                webView: WebView,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: Message?,
            ): Boolean {
                if (isPopup) return false
                val transport = resultMsg?.obj as? WebView.WebViewTransport ?: return false
                transport.webView = openPopup()
                resultMsg.sendToTarget()
                return true
            }

            override fun onCloseWindow(window: WebView) {
                if (window === popupBrowser) closePopup()
            }
        }
        view.webViewClient = object : WebViewClient() {
            override fun doUpdateVisitedHistory(webView: WebView, url: String?, isReload: Boolean) {
                reportHistory()
            }

            override fun shouldOverrideUrlLoading(webView: WebView, request: WebResourceRequest): Boolean {
                val url = request.url
                val scheme = url.scheme?.lowercase()
                if (isPopup && url.toString() == "about:blank") return false
                return scheme != "https"
            }

            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? {
                if (request.isForMainFrame || request.url.scheme?.lowercase() == "https") {
                    recordProfileHost(profile, request.url.toString())
                }
                return super.shouldInterceptRequest(view, request)
            }

            override fun onPageStarted(webView: WebView, url: String, favicon: android.graphics.Bitmap?) {
                recordProfileHost(profile, url)
                if (!isPopup) {
                    failed = false
                    channel.invokeMethod("navigating", null)
                }
                updatePopupTitle(webView, url)
                channel.invokeMethod("loading", visibleUrl ?: url)
            }

            override fun onPageCommitVisible(webView: WebView, url: String) {
                if (desktopMode) injectDesktopViewport(webView)
                if (!isPopup) {
                    val origin = originOfUrl(url)
                    val fallback = if (origin != null) fallbackPendingScripts[origin] else null
                    if (fallback != null) {
                        webView.evaluateJavascript(fallback, null)
                    }
                }
            }

            override fun onPageFinished(webView: WebView, url: String) {
                reportHistory()
                if (desktopMode) injectDesktopViewport(webView)
                updatePopupTitle(webView, url)
                if (!isPopup && !failed && webView.url == url) {
                    val origin = originOfUrl(url)
                    if (origin != null) {
                        val removedHandler = pendingScriptHandlers.remove(origin)
                        val removedFallback = fallbackPendingScripts.remove(origin)
                        if (removedHandler != null) {
                            runCatching { removedHandler.remove() }
                        }
                        if (removedHandler != null || removedFallback != null) {
                            channel.invokeMethod("storageHydrated", origin)
                        }
                    }
                    channel.invokeMethod("document", url)
                }
                if (isPopup || !failed) {
                    channel.invokeMethod("ready", visibleUrl ?: url)
                }
            }

            override fun onReceivedError(
                webView: WebView,
                request: WebResourceRequest,
                error: WebResourceError,
            ) {
                if (request.isForMainFrame) {
                    if (!isPopup) {
                        failed = true
                        channel.invokeMethod("failure", request.url.toString())
                        reportHistory()
                    } else {
                        channel.invokeMethod("ready", visibleUrl)
                    }
                }
            }
        }
    }

    private fun openPopup(): WebView {
        closePopup()
        val popup = WebView(themedContext)
        configureWebView(popup, isPopup = true)

        val density = themedContext.resources.displayMetrics.density
        val padH = (12 * density).toInt()
        val barH = (40 * density).toInt()

        val overlay = LinearLayout(themedContext).apply {
            orientation = LinearLayout.VERTICAL
            isClickable = true
        }
        val bar = LinearLayout(themedContext).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(padH, 0, padH, 0)
        }
        val title = TextView(themedContext).apply {
            text = "新窗口"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
            layoutParams = LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f)
        }
        val close = TextView(themedContext).apply {
            text = "关闭 ✕"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(padH, (8 * density).toInt(), 0, (8 * density).toInt())
            setOnClickListener { closePopup() }
        }
        val divider = View(themedContext).apply {
            setBackgroundColor(Color.parseColor("#26888888"))
        }

        bar.addView(title)
        bar.addView(close)
        overlay.addView(bar, LinearLayout.LayoutParams(MATCH_PARENT, barH))
        overlay.addView(divider, LinearLayout.LayoutParams(MATCH_PARENT, 1.coerceAtLeast((0.6f * density).toInt())))
        overlay.addView(popup, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        container.addView(overlay, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))

        popupOverlay = overlay
        popupHeaderBar = bar
        popupTitleView = title
        popupCloseView = close
        popupBrowser = popup
        reportHistory()
        applyPopupAppearance()
        if (!isActive) setWebViewActive(popup, false)
        return popup
    }

    private fun updatePopupTitle(webView: WebView, url: String?) {
        if (webView !== popupBrowser) return
        val host = url?.let { Uri.parse(it).host }.orEmpty()
        popupTitleView?.text = if (host.isEmpty()) "新窗口" else host
    }

    private fun closePopup() {
        val popup = popupBrowser
        val overlay = popupOverlay
        popupBrowser = null
        popupOverlay = null
        popupHeaderBar = null
        popupTitleView = null
        popupCloseView = null
        if (overlay != null) container.removeView(overlay)
        if (popup != null) {
            popup.webChromeClient = null
            popup.webViewClient = WebViewClient()
            popup.stopLoading()
            popup.destroy()
            reportHistory()
            channel.invokeMethod("ready", browser.url)
        }
    }

    private fun setActive(active: Boolean) {
        isActive = active
        setWebViewActive(browser, active)
        popupBrowser?.let { setWebViewActive(it, active) }
    }

    private fun setDesktopMode(enabled: Boolean) {
        desktopMode = enabled
        applyDesktopMode(browser)
        popupBrowser?.let(::applyDesktopMode)
    }

    private fun applyDesktopMode(view: WebView) {
        view.settings.apply {
            userAgentString = if (desktopMode) {
                desktopWebViewUserAgent(defaultUserAgent)
            } else {
                sanitizeWebViewUserAgent(defaultUserAgent)
            }
            useWideViewPort = desktopMode
            loadWithOverviewMode = desktopMode
            setSupportZoom(desktopMode)
            builtInZoomControls = desktopMode
            displayZoomControls = false
        }
    }

    private fun injectDesktopViewport(view: WebView) {
        view.evaluateJavascript(
            "(function(){var m=document.querySelector('meta[name=viewport]');if(!m){m=document.createElement('meta');m.name='viewport';if(document.head)document.head.appendChild(m);}if(m)m.setAttribute('content','width=1280, initial-scale=0.35, maximum-scale=5.0, user-scalable=yes');})();",
            null,
        )
    }

    private fun setWebViewActive(view: WebView, active: Boolean) {
        if (!active) {
            view.evaluateJavascript(
                "document.querySelectorAll('video,audio').forEach(function(m){m.pause();});",
                null,
            )
            view.onPause()
        } else {
            view.onResume()
        }
    }

    private fun applyAppearance() {
        themedContext.setTheme(
            if (isDark) android.R.style.Theme_Material else android.R.style.Theme_Material_Light
        )
        val config = Configuration(themedContext.resources.configuration)
        val mode = if (isDark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or mode
        browser.dispatchConfigurationChanged(config)
        popupBrowser?.dispatchConfigurationChanged(config)
        applyPopupAppearance()
    }

    private fun applyPopupAppearance() {
        val bg = if (isDark) Color.parseColor("#1B1C24") else Color.parseColor("#F6F7FB")
        val fg = if (isDark) Color.parseColor("#F2F1FA") else Color.parseColor("#202130")
        popupOverlay?.setBackgroundColor(bg)
        popupHeaderBar?.setBackgroundColor(bg)
        popupTitleView?.setTextColor(fg)
        popupCloseView?.setTextColor(fg)
    }

    private fun enqueueDownload(
        url: String?,
        userAgent: String?,
        contentDisposition: String?,
        mimeType: String?,
    ) {
        if (url.isNullOrBlank()) return
        val uri = Uri.parse(url)
        if (uri.scheme?.lowercase() != "https" || uri.host.isNullOrBlank()) return
        val filename = sanitizeFilename(URLUtil.guessFileName(url, contentDisposition, mimeType))
        try {
            val dm = themedContext.getSystemService(Context.DOWNLOAD_SERVICE) as? DownloadManager ?: return
            val request = DownloadManager.Request(uri).apply {
                setTitle(filename)
                if (!mimeType.isNullOrBlank()) setMimeType(mimeType)
                if (!userAgent.isNullOrBlank()) addRequestHeader("User-Agent", userAgent)
                // Read cookies strictly from this isolated profile, never the shared store.
                val cookie = runCatching {
                    ProfileStore.getInstance().getProfile(profile)?.cookieManager?.getCookie(url)
                }.getOrNull()
                if (!cookie.isNullOrBlank()) addRequestHeader("Cookie", cookie)
                setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, filename)
            }
            dm.enqueue(request)
            Toast.makeText(themedContext, "已开始下载 $filename", Toast.LENGTH_SHORT).show()
        } catch (_: Exception) {
            Toast.makeText(themedContext, "无法启动系统下载管理器", Toast.LENGTH_SHORT).show()
        }
    }

    private fun sanitizeFilename(raw: String): String {
        val cleaned = raw.replace(Regex("[/\\\\:\\u0000-\\u001f]"), "_").trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "download" else cleaned
    }

    override fun getView(): View = container

    override fun dispose() {
        cancelChooser(this)
        clearPendingStorageScripts()
        channel.setMethodCallHandler(null)
        closePopup()
        browser.webChromeClient = null
        browser.webViewClient = WebViewClient()
        browser.stopLoading()
        browser.destroy()
    }
}
