// Offline WKWebView composition probe. This never opens a remote URL or a user profile.
// Compile with swiftc as described in MAINTENANCE.md.
import Cocoa
import WebKit

@main
struct CompositionProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        app.run()
    }

    enum ProbeError: Error { case timeout, missingClient, wrongField }

    @MainActor static func run() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: window.contentView!.bounds, configuration: config)
        window.contentView = web
        window.makeFirstResponder(web)
        web.loadHTMLString("""
        <input id="plain"><input id="email" type="email"><input id="cursor">
        <input id="rewrite"><input id="deferred"><input id="direct">
        <script>
        document.querySelector('#cursor').oninput = e => e.target.setSelectionRange(0,0);
        document.querySelector('#rewrite').oninput = e => {
          const v = e.target.value;
          e.target.value = '';
          e.target.value = v;
        };
        document.querySelector('#deferred').oninput = e => {
          if (!e.isComposing) e.target.setSelectionRange(0,0);
        };
        </script>
        """, baseURL: nil)
        for _ in 0..<150 {
            try await Task.sleep(nanoseconds: 40_000_000)
            if !web.isLoading { break }
        }
        guard !web.isLoading else { throw ProbeError.timeout }

        let none = NSRange(location: NSNotFound, length: 0)
        for id in ["plain", "email", "cursor", "rewrite", "deferred", "direct"] {
            let focused = try await web.evaluateJavaScript("""
            document.getElementById('\(id)').focus(); document.activeElement.id
            """)
            guard focused as? String == id else { throw ProbeError.wrongField }
            try await Task.sleep(nanoseconds: 80_000_000)
            guard let client = web.inputContext?.client ??
                    (window.firstResponder as? NSTextInputClient) else { throw ProbeError.missingClient }
            let direct = id == "direct"
            let updates = direct ? ["h", "y", "b", "j"] : ["h", "hy", "hyb", "hybj"]
            var samples = [String]()
            for text in updates {
                if direct {
                    client.insertText(text, replacementRange: none)
                } else {
                    client.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                         replacementRange: none)
                }
                try await Task.sleep(nanoseconds: 60_000_000)
                let value = try await web.evaluateJavaScript("document.activeElement.value")
                samples.append(value as? String ?? "?")
            }
            if !direct {
                client.insertText("你好", replacementRange: none)
                try await Task.sleep(nanoseconds: 60_000_000)
                let result = try await web.evaluateJavaScript("document.activeElement.value")
                samples.append(result as? String ?? "?")
            }
            print(id, samples.joined(separator: " → "))
        }
    }
}
