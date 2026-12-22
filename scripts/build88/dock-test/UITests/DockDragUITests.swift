// Build 88: real finger drags (XCUITest) on the dock rail and the edge tab,
// each starting on a SwiftUI button, held still at the end so the gesture is
// still active when the app's per-frame samples are checked.
import XCTest

final class DockDragUITests: XCTestCase {
	func value(_ text: String, _ line: String, _ key: String) -> String {
		let row = text.split(separator: "\n").first { $0.hasPrefix(line + " ") } ?? ""
		return row.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? ""
	}

	func drag(_ app: XCUIApplication, _ element: XCUIElement, by offset: CGVector, name: String) {
		let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
		let end = start.withOffset(offset)
		start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1.0)
		let result = app.staticTexts["result"]
		let text = result.label
		print("DOCK-TEST \(text.replacingOccurrences(of: "\n", with: " | "))")
		XCTAssertGreaterThanOrEqual(Int(value(text, name, "samples")) ?? 0, 10, "\(name): followed the finger on many frames while it moved")
		XCTAssertGreaterThanOrEqual(Int(value(text, name, "positions")) ?? 0, 10, "\(name): many distinct intermediate positions")
		XCTAssertGreaterThanOrEqual(Int(value(text, name, "travel")) ?? 0, 100, "\(name): the drag travelled")
		XCTAssertLessThanOrEqual(Double(value(text, name, "lag")) ?? 99, 1.0, "\(name): frame = start + translation on every frame")
		XCTAssertLessThanOrEqual(Double(value(text, name, "drawnOff")) ?? 99, 0.5, "\(name): what is drawn is where the view is (no animation)")
		XCTAssertEqual(value(text, name, "animations"), "0", "\(name): no animation attached while dragging")
		XCTAssertEqual(value(text, name, "hits"), "true", "\(name): touches land on the dock where it is drawn")
		XCTAssertEqual(value(text, name, "settleAfterLift"), "true", "\(name): settled (and would be saved) once, after the finger lifted")
	}

	func testDockAndEdgeTabFollowFinger() {
		let app = XCUIApplication()
		app.launch()
		XCTAssertTrue(app.staticTexts["result"].waitForExistence(timeout: 10))
		// A plain tap still reaches the dock's buttons.
		app.buttons["rail-button-1"].tap()
		sleep(1)
		XCTAssertTrue(app.staticTexts["result"].label.hasSuffix("taps=1"), "tap reaches the dock's button")
		drag(app, app.buttons["rail-button-1"], by: CGVector(dx: -180, dy: 160), name: "rail")
		drag(app, app.buttons["tab-button"], by: CGVector(dx: -200, dy: -260), name: "tab")
		sleep(1)
		XCTAssertTrue(app.staticTexts["result"].label.hasSuffix("taps=1"), "a drag that starts on a button does not press it")
	}
}
