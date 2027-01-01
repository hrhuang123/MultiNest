// Optional macOS smoke test for the locally supplied Immersive Translate userscript.
// The Flutter test creates assembled.js. See MAINTENANCE.md. No account is opened.
import Cocoa
import WebKit

@main
@MainActor
final class TranslationProbe: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    let world = WKContentWorld.world(name: "MultiNestScripts")
    var web: WKWebView!
    var menus = 0
    var blocked = 0

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let probe = TranslationProbe()
        probe.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            print("Timed out waiting for the synthetic document")
            exit(1)
        }
        withExtendedLifetime(probe) { app.run() }
    }

    func start() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self, contentWorld: world, name: "multiNest")
        let rules = #"[{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "MultiNest-Translation-Probe", encodedContentRuleList: rules
        ) { list, _ in
            guard let list else { exit(1) }
            config.userContentController.add(list)
            self.web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            self.web.navigationDelegate = self
            self.web.loadHTMLString("""
                <html lang="en"><head>
                <meta http-equiv="Content-Security-Policy" content="connect-src 'none'">
                </head><body><h1>Sample page</h1>
                <p>This document checks translation controls without signing into any account.</p>
                </body></html>
                """, baseURL: URL(string: "https://muse.ai/"))
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let raw = message.body as? String,
              let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let type = obj["type"] as? String else {
            replyHandler(nil, "Invalid request")
            return
        }
        if type == "menu" { menus = (obj["data"] as? [Any])?.count ?? 0 }
        if type == "http" { blocked += 1 }
        replyHandler(type == "http" ? #"{"ok":false}"# : #"{"ok":true}"#, nil)
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard let source = try? String(contentsOfFile: "build/extension-check/assembled.js", encoding: .utf8) else {
            print("Missing assembled.js. Run the optional Flutter test first.")
            exit(1)
        }
        view.evaluateJavaScript(source, in: nil, in: world) { result in
            guard case .success(let value) = result, value as? Bool == true else {
                print("Script failed to initialize")
                exit(1)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let selector = "!!document.querySelector('[id*=immersive],[class*=immersive]')"
                view.evaluateJavaScript(selector, in: nil, in: self.world) { response in
                    let ui = (try? response.get()) as? Bool == true
                    print("Translation controls: \(ui), menus: \(self.menus), blocked GM requests: \(self.blocked)")
                    exit(ui && self.menus > 0 ? 0 : 1)
                }
            }
        }
    }
}
