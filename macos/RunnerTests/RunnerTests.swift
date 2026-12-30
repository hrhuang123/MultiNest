import Cocoa
import FlutterMacOS
import WebKit
import XCTest
@testable import MultiNest

final class RunnerTests: XCTestCase {
  func testOpenPanelConfigurationMatchesSelectionMode() {
    let panel = NSOpenPanel()

    configureMuseOpenPanel(panel, allowsMultipleSelection: false, allowsDirectories: false)
    XCTAssertTrue(panel.canChooseFiles)
    XCTAssertFalse(panel.canChooseDirectories)
    XCTAssertFalse(panel.allowsMultipleSelection)

    configureMuseOpenPanel(panel, allowsMultipleSelection: true, allowsDirectories: false)
    XCTAssertTrue(panel.canChooseFiles)
    XCTAssertFalse(panel.canChooseDirectories)
    XCTAssertTrue(panel.allowsMultipleSelection)

    configureMuseOpenPanel(panel, allowsMultipleSelection: true, allowsDirectories: true)
    XCTAssertFalse(panel.canChooseFiles)
    XCTAssertTrue(panel.canChooseDirectories)
    XCTAssertTrue(panel.allowsMultipleSelection)
  }

  func testStandardSafariUserAgentTokenIncludesVersionAndSafari() {
    let ver = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 1)
    let token = standardSafariApplicationName(defaultName: nil, version: ver)
    XCTAssertEqual(token, "Version/15.4 Safari/605.1.15")
  }

  func testAttachmentDetectionAndFilenameSanitization() {
    let url = URL(string: "https://muse.ai/export.csv")!
    let attachment = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Disposition": "Attachment; filename=\"export.csv\""]
    )!
    let inline = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Disposition": "inline"]
    )!
    XCTAssertTrue(isAttachmentResponse(attachment))
    XCTAssertFalse(isAttachmentResponse(inline))

    XCTAssertEqual(sanitizeDownloadFilename("../../secret/report:1.csv\n"), "secret_report_1.csv")
    XCTAssertEqual(sanitizeDownloadFilename("../../"), "download")
    XCTAssertEqual(sanitizeDownloadFilename(".."), "download")
    XCTAssertEqual(sanitizeDownloadFilename("   "), "download")
  }
}
