import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let visible = screen?.visibleFrame ?? frame
    let width = min(1180, visible.width * 0.90)
    let height = min(800, visible.height * 0.88)
    let windowFrame = NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                             width: width, height: height)
    contentMinSize = NSSize(width: 380, height: 360)
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    MuseBrowserFactory.register(flutterViewController.registrar(forPlugin: "MuseBrowser"))
    super.awakeFromNib()
    title = "MultiNest"
  }
}
