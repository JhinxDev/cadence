import XCTest

final class CadenceUITests: XCTestCase {
    @MainActor
    func testDemoStarts() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-mode"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20))
    }
}
