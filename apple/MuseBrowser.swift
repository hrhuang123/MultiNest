import WebKit
#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
#endif

private let channelName = "muse/browser"

#if !os(iOS)
func configureMuseOpenPanel(_ panel: NSOpenPanel, allowsMultipleSelection: Bool, allowsDirectories: Bool) {
    panel.canChooseFiles = !allowsDirectories
    panel.canChooseDirectories = allowsDirectories
    panel.allowsMultipleSelection = allowsMultipleSelection
}
#endif

func standardSafariApplicationName(
    defaultName: String?,
    version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
) -> String {
    let ver = "Version/\(version.majorVersion).\(version.minorVersion)"
    #if os(iOS)
    let mobile = defaultName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let token = mobile.isEmpty ? "Mobile/15E148" : mobile
    return "\(ver) \(token) Safari/604.1"
    #else
    return "\(ver) Safari/605.1.15"
    #endif
}

func standardDesktopSafariUserAgent(
    version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
) -> String {
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version.majorVersion).\(version.minorVersion) Safari/605.1.15"
}

func isAttachmentResponse(_ response: URLResponse) -> Bool {
    guard let http = response as? HTTPURLResponse,
          let disposition = http.value(forHTTPHeaderField: "Content-Disposition") else {
        return false
    }
    return disposition.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .hasPrefix("attachment")
}

func sanitizeDownloadFilename(_ raw: String) -> String {
    let invalid = CharacterSet(charactersIn: "/\\:\0")
        .union(.controlCharacters)
        .union(.newlines)
    let cleaned = raw
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .components(separatedBy: invalid)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        .joined(separator: "_")
    return cleaned.isEmpty ? "download" : cleaned
}

final class MuseBrowserFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    private static var activeReaders: Set<OffscreenStorageReader> = []

    static func register(_ registrar: FlutterPluginRegistrar) {
        #if os(iOS)
        let messenger = registrar.messenger()
        registrar.register(MuseBrowserFactory(messenger), withId: channelName)
        #else
        let messenger = registrar.messenger
        registrar.register(MuseBrowserFactory(messenger), withId: channelName)
        #endif
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            switch call.method {
            case "check": result(nil)
            case "support":
                result(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path)
            case "delete":
                guard let value = call.arguments as? String, let id = UUID(uuidString: value) else {
                    result(FlutterError(code: "invalid", message: "账号标识无效", details: nil))
                    return
                }
                // Removing a store by identifier before WebKit initializes its run loop
                // can crash on a cold launch. Clear only this profile's site data.
                let store = WKWebsiteDataStore(forIdentifier: id)
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                 modifiedSince: .distantPast) {
                    result(nil)
                }
            case "hasSession":
                guard let value = call.arguments as? String, let id = UUID(uuidString: value) else {
                    result(false)
                    return
                }
                let store = WKWebsiteDataStore(forIdentifier: id)
                store.httpCookieStore.getAllCookies { cookies in
                    let now = Date()
                    if cookies.contains(where: { $0.expiresDate == nil || $0.expiresDate! > now }) {
                        result(true)
                        return
                    }
                    store.fetchDataRecords(ofTypes: [WKWebsiteDataTypeLocalStorage]) { records in
                        result(!records.isEmpty)
                    }
                }
            case "hasLocalStorage":
                guard let value = call.arguments as? String, let id = UUID(uuidString: value) else {
                    result(false)
                    return
                }
                let store = WKWebsiteDataStore(forIdentifier: id)
                store.fetchDataRecords(ofTypes: [WKWebsiteDataTypeLocalStorage]) { records in
                    result(!records.isEmpty)
                }
            case "exportCookies":
                guard let value = call.arguments as? String, let id = UUID(uuidString: value) else {
                    result(FlutterError(code: "invalid", message: "账号标识无效", details: nil))
                    return
                }
                let store = WKWebsiteDataStore(forIdentifier: id)
                store.httpCookieStore.getAllCookies { cookies in
                    let now = Date()
                    var list: [[String: Any]] = []
                    list.reserveCapacity(cookies.count)
                    for cookie in cookies {
                        if let exp = cookie.expiresDate, exp <= now { continue }
                        var item: [String: Any] = [
                            "name": cookie.name,
                            "value": cookie.value,
                            "domain": cookie.domain,
                            "path": cookie.path,
                            "secure": cookie.isSecure,
                            "httpOnly": cookie.isHTTPOnly,
                        ]
                        if let exp = cookie.expiresDate {
                            item["expires"] = Int(exp.timeIntervalSince1970)
                        }
                        if let sameSite = cookie.sameSitePolicy?.rawValue, !sameSite.isEmpty {
                            item["sameSite"] = sameSite
                        }
                        list.append(item)
                    }
                    result(list)
                }
            case "importCookies":
                guard let args = call.arguments as? [String: Any],
                      let value = args["accountId"] as? String,
                      let id = UUID(uuidString: value),
                      let rawList = args["cookies"] as? [[String: Any]] else {
                    result(FlutterError(code: "invalid", message: "无效的 Cookie 参数", details: nil))
                    return
                }
                let store = WKWebsiteDataStore(forIdentifier: id)
                let cookies = rawList.compactMap(buildHTTPCookie(from:))
                if cookies.isEmpty {
                    result(0)
                    return
                }
                let group = DispatchGroup()
                for cookie in cookies {
                    group.enter()
                    store.httpCookieStore.setCookie(cookie) {
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    result(cookies.count)
                }
            case "exportLocalStorageOffscreen":
                guard let args = call.arguments as? [String: Any],
                      let value = args["accountId"] as? String,
                      let id = UUID(uuidString: value),
                      let origins = args["origins"] as? [String] else {
                    result([String: [String: String]]())
                    return
                }
                let validURLs = origins.compactMap { raw -> URL? in
                    guard let url = URL(string: raw), url.scheme == "https", url.host?.isEmpty == false else {
                        return nil
                    }
                    return url
                }
                if validURLs.isEmpty {
                    result([String: [String: String]]())
                    return
                }
                let reader = OffscreenStorageReader(identifier: id, urls: validURLs)
                activeReaders.insert(reader)
                reader.start { exported in
                    activeReaders.remove(reader)
                    result(exported)
                }
            default: result(FlutterMethodNotImplemented)
            }
        }
    }

    private init(_ messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
    }

    #if os(iOS)
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
        MuseBrowserContainer(frame, id, args, messenger)
    }
    #else
    func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withViewIdentifier id: Int64, arguments args: Any?) -> NSView {
        MuseBrowserContainer(.zero, id, args, messenger)
    }
    #endif
}

#if os(iOS)
private typealias PlatformContainerView = UIView
extension MuseBrowserContainer: FlutterPlatformView {
    func view() -> UIView { self }
}
#else
private typealias PlatformContainerView = NSView

private final class ShortcutWebView: WKWebView {
    var shortcutHandler: ((String) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "r":
                if shortcutHandler?("reload") == true { return true }
            case "[":
                if shortcutHandler?("back") == true { return true }
            case "]":
                if shortcutHandler?("forward") == true { return true }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
#endif

private final class ScriptMessages: NSObject, WKScriptMessageHandlerWithReply {
    let channel: FlutterMethodChannel
    weak var main: WKWebView?
    init(_ channel: FlutterMethodChannel) { self.channel = channel }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let main, message.webView === main, message.frameInfo.isMainFrame,
              let raw = message.body as? String, raw.utf8.count <= 2097152 else {
            replyHandler(nil, "Not available")
            return
        }
        channel.invokeMethod("scriptMessage", arguments: raw) { value in
            replyHandler(value as? String ?? "{}", nil)
        }
    }
}

private func buildHTTPCookie(from map: [String: Any]) -> HTTPCookie? {
    guard let name = map["name"] as? String, !name.isEmpty,
          let value = map["value"] as? String,
          let domain = map["domain"] as? String, !domain.isEmpty else {
        return nil
    }
    let path = (map["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
    var props: [HTTPCookiePropertyKey: Any] = [
        .name: name,
        .value: value,
        .domain: domain,
        .path: path,
    ]
    if let expires = map["expires"] as? NSNumber, expires.doubleValue > 0 {
        props[.expires] = Date(timeIntervalSince1970: expires.doubleValue)
    }
    if (map["secure"] as? Bool) == true {
        props[.secure] = "TRUE"
    }
    if (map["httpOnly"] as? Bool) == true {
        props[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE"
    }
    if let sameSite = map["sameSite"] as? String, !sameSite.isEmpty {
        props[.sameSitePolicy] = HTTPCookieStringPolicy(rawValue: sameSite)
    }
    if let cookie = HTTPCookie(properties: props) {
        return cookie
    }
    if let rawUrl = map["url"] as? String, let originURL = URL(string: rawUrl) {
        props[.originURL] = originURL
        return HTTPCookie(properties: props)
    }
    return nil
}

private let readLocalStorageJS = """
(function(){
  try {
    var out = {};
    var n = window.localStorage.length;
    for (var i = 0; i < n; i++) {
      var k = window.localStorage.key(i);
      if (k !== null) {
        var v = window.localStorage.getItem(k);
        if (typeof v === 'string' && v.length <= 131072) {
          out[k] = v;
        }
      }
    }
    return JSON.stringify({origin: window.location.origin, entries: out});
  } catch (_) {
    return null;
  }
})();
"""

private func parseOriginAndStorage(_ raw: Any?) -> (String, [String: String])? {
    guard let json = raw as? String,
          let data = json.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let origin = dict["origin"] as? String,
          origin.hasPrefix("https://"),
          let entries = dict["entries"] as? [String: String] else {
        return nil
    }
    return (origin, entries)
}

private final class OffscreenStorageReader: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var queue: [URL]
    private var collected: [String: [String: String]] = [:]
    private var completion: (([String: [String: String]]) -> Void)?
    private var timeoutWork: DispatchWorkItem?
    private var finished = false

    init(identifier: UUID, urls: [URL]) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        config.applicationNameForUserAgent = standardSafariApplicationName(
            defaultName: config.applicationNameForUserAgent
        )
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        webView = WKWebView(frame: .zero, configuration: config)
        queue = urls
        super.init()
        webView.navigationDelegate = self
    }

    func start(_ completion: @escaping ([String: [String: String]]) -> Void) {
        self.completion = completion
        loadNext()
    }

    private func loadNext() {
        timeoutWork?.cancel()
        timeoutWork = nil
        guard !finished else { return }
        guard !queue.isEmpty else {
            finish()
            return
        }
        let next = queue.removeFirst()
        let work = DispatchWorkItem { [weak self] in
            self?.captureAndContinue()
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
        webView.load(URLRequest(url: next))
    }

    private func captureAndContinue() {
        timeoutWork?.cancel()
        timeoutWork = nil
        guard !finished else { return }
        webView.evaluateJavaScript(readLocalStorageJS) { [weak self] value, _ in
            guard let self, !self.finished else { return }
            if let (origin, entries) = parseOriginAndStorage(value), !entries.isEmpty {
                self.collected[origin] = entries
            }
            self.loadNext()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        let cb = completion
        completion = nil
        cb?(collected)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        captureAndContinue()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadNext()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadNext()
    }
}

private final class MuseBrowserContainer: PlatformContainerView, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private let channel: FlutterMethodChannel
    private let mainWebView: WKWebView
    private var popupOverlay: PlatformContainerView?
    private var popupWebView: WKWebView?
    private var historyObservers: [NSKeyValueObservation] = []
    private var isDark = false
    private var isActive = true
    private var desktopMode = false
    private var pendingStorageScripts: [String: String] = [:]
    #if os(iOS)
    private var popupTitleLabel: UILabel?
    private var downloadDestinations: [ObjectIdentifier: URL] = [:]
    #else
    private var popupTitleLabel: NSTextField?
    private weak var openPanel: NSOpenPanel?
    private weak var savePanel: NSSavePanel?
    #endif

    init(_ frame: CGRect, _ id: Int64, _ args: Any?, _ messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "\(channelName)/\(id)", binaryMessenger: messenger)
        let config = WKWebViewConfiguration()
        let identifier = (args as? String).flatMap(UUID.init(uuidString:))
        // A missing identifier must never fall back to the shared website data store.
        config.websiteDataStore = identifier.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent()
        config.applicationNameForUserAgent = standardSafariApplicationName(
            defaultName: config.applicationNameForUserAgent
        )
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        mainWebView = WKWebView(frame: frame, configuration: config)
        #else
        mainWebView = ShortcutWebView(frame: frame, configuration: config)
        #endif
        super.init(frame: frame)

        let bridge = ScriptMessages(channel)
        bridge.main = mainWebView
        mainWebView.configuration.userContentController.addScriptMessageHandler(
            bridge, contentWorld: .world(name: "MultiNestScripts"), name: "multiNest")
        configureWebView(mainWebView)
        observeHistory()
        embedFill(mainWebView, in: self)

        channel.setMethodCallHandler { [weak self] call, result in
            guard let self, identifier != nil else {
                result(FlutterError(code: "invalid", message: "无法打开账号", details: nil))
                return
            }
            switch call.method {
            case "reloadScripts": self.mainWebView.reload()
            case "script":
                guard let source = call.arguments as? String else { result(nil); return }
                self.mainWebView.evaluateJavaScript(source, in: nil, in: .world(name: "MultiNestScripts")) { value in
                    switch value {
                    case .success: result(true)
                    case .failure: result(false)
                    }
                }
                return
            case "readLocalStorage":
                self.mainWebView.evaluateJavaScript(readLocalStorageJS) { value, _ in
                    if let (origin, entries) = parseOriginAndStorage(value) {
                        result(["origin": origin, "entries": entries])
                    } else {
                        result(nil)
                    }
                }
                return
            case "setPendingLocalStorage":
                if let scripts = call.arguments as? [String: String] {
                    self.pendingStorageScripts = scripts
                } else {
                    self.pendingStorageScripts = [:]
                }
                self.rebuildPendingStorageScripts()
            case "appearance":
                self.isDark = call.arguments as? String == "dark"
                self.applyAppearance()
            case "active":
                let active = call.arguments as? Bool ?? true
                self.setActive(active)
            case "desktopMode":
                let enabled = call.arguments as? Bool ?? false
                self.setDesktopMode(enabled)
            case "home", "reload":
                if call.method == "reload",
                   call.arguments == nil || (call.arguments as? String) == self.currentWebView.url?.absoluteString {
                    self.currentWebView.reload()
                    result(nil)
                    return
                }
                guard let raw = call.arguments as? String, let url = URL(string: raw),
                      url.scheme == "https", url.host?.isEmpty == false,
                      url.user == nil, url.password == nil else {
                    result(FlutterError(code: "invalid", message: "网站地址无效", details: nil))
                    return
                }
                self.closePopup()
                self.mainWebView.load(URLRequest(url: url))
            case "back":
                self.handleBack()
            case "forward":
                self.currentWebView.goForward()
            default:
                result(FlutterMethodNotImplemented)
                return
            }
            result(nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("MuseBrowserContainer requires a profile") }

    deinit {
        channel.setMethodCallHandler(nil)
        #if !os(iOS)
        openPanel?.cancel(nil)
        savePanel?.cancel(nil)
        #endif
        popupWebView?.navigationDelegate = nil
        popupWebView?.uiDelegate = nil
        mainWebView.navigationDelegate = nil
        mainWebView.uiDelegate = nil
    }

    private var currentWebView: WKWebView { popupWebView ?? mainWebView }

    // Observe the visible window, including same-document history changes.
    private func observeHistory() {
        let view = currentWebView
        historyObservers = [
            view.observe(\.canGoBack) { [weak self] _, _ in self?.reportHistory() },
            view.observe(\.canGoForward) { [weak self] _, _ in self?.reportHistory() },
            view.observe(\.url) { [weak self] _, _ in self?.reportHistory() },
        ]
    }

    private func reportHistory() {
        var state: [String: Any] = [
            "back": popupWebView != nil || currentWebView.canGoBack,
            "forward": currentWebView.canGoForward,
        ]
        state["url"] = visibleURLString
        channel.invokeMethod("history", arguments: state)
    }

    private var visibleURLString: String? {
        if let popupURL = popupWebView?.url, popupURL.scheme?.lowercased() == "https" {
            return popupURL.absoluteString
        }
        return mainWebView.url?.absoluteString
    }

    private func configureWebView(_ webView: WKWebView) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if !os(iOS)
        if let shortcutView = webView as? ShortcutWebView {
            shortcutView.shortcutHandler = { [weak self] action in
                guard let self else { return false }
                switch action {
                case "reload":
                    self.currentWebView.reload()
                    return true
                case "back":
                    self.handleBack()
                    return true
                case "forward":
                    self.currentWebView.goForward()
                    return true
                default:
                    return false
                }
            }
        }
        #endif
    }

    private func embedFill(_ child: PlatformContainerView, in parent: PlatformContainerView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    private func handleBack() {
        if let popup = popupWebView {
            if popup.canGoBack {
                popup.goBack()
            } else {
                closePopup()
            }
        } else {
            mainWebView.goBack()
        }
    }

    private func rebuildPendingStorageScripts() {
        let controller = mainWebView.configuration.userContentController
        controller.removeAllUserScripts()
        for (_, source) in pendingStorageScripts {
            controller.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
    }

    private func originOf(_ url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            return nil
        }
        if let port = url.port {
            return "https://\(host):\(port)"
        }
        return "https://\(host)"
    }

    private func setActive(_ active: Bool) {
        isActive = active
        mainWebView.setAllMediaPlaybackSuspended(!active, completionHandler: nil)
        popupWebView?.setAllMediaPlaybackSuspended(!active, completionHandler: nil)
    }

    private func setDesktopMode(_ enabled: Bool) {
        desktopMode = enabled
        #if os(iOS)
        applyDesktopMode(to: mainWebView)
        if let popup = popupWebView {
            applyDesktopMode(to: popup)
        }
        #endif
    }

    #if os(iOS)
    private func applyDesktopMode(to webView: WKWebView) {
        webView.configuration.defaultWebpagePreferences.preferredContentMode = desktopMode ? .desktop : .mobile
        webView.customUserAgent = desktopMode ? standardDesktopSafariUserAgent() : nil
    }
    #endif

    private func applyAppearance() {
        #if os(iOS)
        let style: UIUserInterfaceStyle = isDark ? .dark : .light
        overrideUserInterfaceStyle = style
        mainWebView.overrideUserInterfaceStyle = style
        popupWebView?.overrideUserInterfaceStyle = style
        popupOverlay?.backgroundColor = isDark
            ? UIColor(white: 0.10, alpha: 1.0)
            : UIColor(white: 0.97, alpha: 1.0)
        popupTitleLabel?.textColor = isDark ? .white : .black
        #else
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        self.appearance = appearance
        mainWebView.appearance = appearance
        popupWebView?.appearance = appearance
        popupOverlay?.appearance = appearance
        popupOverlay?.layer?.backgroundColor = (isDark
            ? NSColor(calibratedWhite: 0.11, alpha: 1.0)
            : NSColor(calibratedWhite: 0.97, alpha: 1.0)).cgColor
        #endif
    }

    private func openPopup(with configuration: WKWebViewConfiguration) -> WKWebView {
        closePopup()
        configuration.applicationNameForUserAgent = standardSafariApplicationName(
            defaultName: configuration.applicationNameForUserAgent
        )
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        let popup = WKWebView(frame: bounds, configuration: configuration)
        configureWebView(popup)

        let overlay = UIView(frame: bounds)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.text = "新窗口"

        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        closeBtn.addTarget(self, action: #selector(closePopupAction), for: .touchUpInside)

        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = UIColor.separator

        popup.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(label)
        bar.addSubview(closeBtn)
        overlay.addSubview(bar)
        overlay.addSubview(divider)
        overlay.addSubview(popup)
        addSubview(overlay)

        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),

            bar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: overlay.topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 38),

            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -8),

            closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            divider.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            divider.topAnchor.constraint(equalTo: bar.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            popup.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            popup.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            popup.topAnchor.constraint(equalTo: divider.bottomAnchor),
            popup.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
        ])
        popupTitleLabel = label
        #else
        let popup = ShortcutWebView(frame: bounds, configuration: configuration)
        configureWebView(popup)

        let overlay = NSView(frame: bounds)
        overlay.wantsLayer = true
        overlay.translatesAutoresizingMaskIntoConstraints = false

        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "新窗口")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let closeBtn = NSButton(title: "关闭 ✕", target: self, action: #selector(closePopupAction))
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.bezelStyle = .inline
        closeBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        popup.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(label)
        bar.addSubview(closeBtn)
        overlay.addSubview(bar)
        overlay.addSubview(divider)
        overlay.addSubview(popup)
        addSubview(overlay)

        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),

            bar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: overlay.topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 34),

            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -8),

            closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            divider.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            divider.topAnchor.constraint(equalTo: bar.bottomAnchor),

            popup.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            popup.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            popup.topAnchor.constraint(equalTo: divider.bottomAnchor),
            popup.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
        ])
        popupTitleLabel = label
        #endif

        popupOverlay = overlay
        popupWebView = popup
        observeHistory()
        reportHistory()
        applyAppearance()
        #if os(iOS)
        applyDesktopMode(to: popup)
        #endif
        if !isActive {
            popup.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }
        return popup
    }

    @objc private func closePopupAction() {
        closePopup()
    }

    private func closePopup() {
        guard popupOverlay != nil || popupWebView != nil else { return }
        popupWebView?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        popupWebView?.stopLoading()
        popupWebView?.navigationDelegate = nil
        popupWebView?.uiDelegate = nil
        popupOverlay?.removeFromSuperview()
        popupOverlay = nil
        popupWebView = nil
        popupTitleLabel = nil
        observeHistory()
        reportHistory()
        channel.invokeMethod("ready", arguments: mainWebView.url?.absoluteString)
    }

    private func updatePopupHeader(for webView: WKWebView) {
        guard webView === popupWebView else { return }
        let host = webView.url?.host ?? ""
        let text = host.isEmpty ? "新窗口" : host
        #if os(iOS)
        popupTitleLabel?.text = text
        #else
        popupTitleLabel?.stringValue = text
        #endif
    }

    // MARK: - WKNavigationDelegate

    private func navigationPolicy(for action: WKNavigationAction, in webView: WKWebView) -> WKNavigationActionPolicy {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased()
        if scheme == "file" {
            return .cancel
        }
        if action.shouldPerformDownload {
            return .download
        }
        if action.targetFrame?.isMainFrame != false {
            let isPopupBlank = (webView === popupWebView) && (url?.absoluteString == "about:blank")
            if scheme != "https" && !isPopupBlank {
                return .cancel
            }
        }
        return .allow
    }

    #if os(iOS)
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = desktopMode ? .desktop : .mobile
        decisionHandler(navigationPolicy(for: action, in: webView), preferences)
    }
    #else
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationPolicy(for: action, in: webView))
    }
    #endif

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType || isAttachmentResponse(navigationResponse.response) {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if webView === popupWebView {
            if action.targetFrame == nil, action.request.url?.scheme?.lowercased() == "https" {
                webView.load(action.request)
            }
            return nil
        }
        return openPopup(with: configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popupWebView {
            closePopup()
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updatePopupHeader(for: webView)
        if webView === mainWebView { channel.invokeMethod("navigating", arguments: nil) }
        channel.invokeMethod("loading", arguments: visibleURLString)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updatePopupHeader(for: webView)
        if webView === mainWebView {
            if let origin = originOf(webView.url), pendingStorageScripts.removeValue(forKey: origin) != nil {
                rebuildPendingStorageScripts()
                channel.invokeMethod("storageHydrated", arguments: origin)
            }
            channel.invokeMethod("document", arguments: webView.url?.absoluteString)
        }
        channel.invokeMethod("ready", arguments: visibleURLString)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webViewFailure(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        webViewFailure(webView, error)
    }

    private func webViewFailure(_ webView: WKWebView, _ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        // Error code 102 is WebKit's internal frameLoadInterruptedByPolicyChange when turning a load into a WKDownload.
        let nsError = error as NSError
        if nsError.domain == WKError.errorDomain && nsError.code == 102 {
            channel.invokeMethod("ready", arguments: visibleURLString)
            return
        }
        if webView === mainWebView {
            let failed = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            channel.invokeMethod("failure", arguments: failed?.absoluteString
                ?? nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
        } else {
            channel.invokeMethod("ready", arguments: visibleURLString)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === popupWebView {
            closePopup()
        } else {
            channel.invokeMethod("failure", arguments: nil)
        }
    }

    // MARK: - File Upload & Download

    #if !os(iOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        var completed = false
        let finish: ([URL]?) -> Void = { urls in
            guard !completed else { return }
            completed = true
            completionHandler(urls)
        }
        guard let window = self.window else {
            finish(nil)
            return
        }
        openPanel?.cancel(nil)
        let panel = NSOpenPanel()
        configureMuseOpenPanel(
            panel,
            allowsMultipleSelection: parameters.allowsMultipleSelection,
            allowsDirectories: parameters.allowsDirectories
        )
        openPanel = panel
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            if self?.openPanel === panel { self?.openPanel = nil }
            finish(response == .OK ? panel?.urls : nil)
        }
    }
    #endif

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let filename = sanitizeDownloadFilename(suggestedFilename)
        #if os(iOS)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("multinest-dl-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(filename)
            downloadDestinations[ObjectIdentifier(download)] = destination
            completionHandler(destination)
        } catch {
            completionHandler(nil)
        }
        #else
        var completed = false
        let finish: (URL?) -> Void = { url in
            guard !completed else { return }
            completed = true
            completionHandler(url)
        }
        guard let window = self.window else {
            finish(nil)
            return
        }
        savePanel?.cancel(nil)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        savePanel = panel
        panel.beginSheetModal(for: window) { [weak self, weak panel] result in
            if self?.savePanel === panel { self?.savePanel = nil }
            guard result == .OK, let destination = panel?.url else {
                finish(nil)
                return
            }
            try? FileManager.default.removeItem(at: destination)
            finish(destination)
        }
        #endif
    }

    func downloadDidFinish(_ download: WKDownload) {
        #if os(iOS)
        guard let fileURL = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)),
              let presenter = topViewController() else {
            return
        }
        let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        }
        activity.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        }
        presenter.present(activity, animated: true)
        #endif
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        #if os(iOS)
        if let fileURL = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        }
        #endif
    }

    #if os(iOS)
    private func topViewController() -> UIViewController? {
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
    #endif
}
