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
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File

private const val CHANNEL = "muse/browser"
private const val FILE_CHOOSER_REQUEST = 1001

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
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                result.error("unsupported", "请更新 Android 系统 WebView 以支持账号隔离。", null)
            } else when (call.method) {
                "check" -> result.success(null)
                "delete" -> try {
                    ProfileStore.getInstance().deleteProfile(call.arguments as String)
                    result.success(null)
                } catch (e: IllegalStateException) {
                    result.error("busy", "浏览器仍在使用此账号。", null)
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

    init {
        configureWebView(browser, isPopup = false)
        container.addView(browser, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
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
                "home" -> {
                    val url = Uri.parse(call.arguments as? String ?: "")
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
                "reload" -> (popupBrowser ?: browser).reload()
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
            override fun shouldOverrideUrlLoading(webView: WebView, request: WebResourceRequest): Boolean {
                val url = request.url
                val scheme = url.scheme?.lowercase()
                if (isPopup && url.toString() == "about:blank") return false
                return scheme != "https"
            }

            override fun onPageStarted(webView: WebView, url: String, favicon: android.graphics.Bitmap?) {
                if (!isPopup) failed = false
                updatePopupTitle(webView, url)
                channel.invokeMethod("loading", visibleUrl ?: url)
            }

            override fun onPageCommitVisible(webView: WebView, url: String) {
                if (desktopMode) injectDesktopViewport(webView)
            }

            override fun onPageFinished(webView: WebView, url: String) {
                if (desktopMode) injectDesktopViewport(webView)
                updatePopupTitle(webView, url)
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
                        channel.invokeMethod("failure", null)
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
        channel.setMethodCallHandler(null)
        closePopup()
        browser.webChromeClient = null
        browser.webViewClient = WebViewClient()
        browser.stopLoading()
        browser.destroy()
    }
}
