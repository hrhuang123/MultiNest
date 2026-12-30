import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = registrar(forPlugin: "MuseBrowser") {
      MuseBrowserFactory.register(registrar)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
