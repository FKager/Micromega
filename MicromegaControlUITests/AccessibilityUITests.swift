import XCTest

/// Runs against the in-app demo amplifier (`-demo`), in German, the way the
/// app is used with VoiceOver.
final class AccessibilityUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_AT"]
    }

    private func launchDemo() {
        app.launchArguments += ["-demo", "YES"]
        app.launch()
        XCTAssertTrue(volume.waitForExistence(timeout: 10))
    }

    private var volume: XCUIElement { app.descendants(matching: .any)["Lautstärke"].firstMatch }

    func testControlScreenSpeaksStateInGerman() {
        launchDemo()
        waitForValue("12 von 32", of: volume)

        let power = app.switches["Ein/Aus"]
        XCTAssertTrue(power.exists)
        XCTAssertEqual(power.value as? String, "Ein")
        XCTAssertEqual(app.switches["Stumm"].value as? String, "Aus")
        XCTAssertEqual(app.buttons["Eingang"].value as? String, "AirPlay")
        XCTAssertTrue(app.buttons["Lauter"].exists)
        XCTAssertTrue(app.buttons["Leiser"].exists)
        XCTAssertTrue(app.buttons["Einstellungen"].exists)
    }

    func testLouderAndQuieterChangeSpokenValueByOneStep() {
        launchDemo()
        waitForValue("12 von 32", of: volume)
        app.buttons["Lauter"].tap()
        waitForValue("13 von 32", of: volume)
        app.buttons["Leiser"].tap()
        app.buttons["Leiser"].tap()
        waitForValue("11 von 32", of: volume)
    }

    private func waitForValue(_ value: String, of element: XCUIElement, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    func testMuteIsSpokenInVolumeValue() {
        launchDemo()
        app.switches["Stumm"].tap()
        let muted = NSPredicate(format: "value BEGINSWITH 'Stumm'")
        expectation(for: muted, evaluatedWith: volume)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.switches["Stumm"].value as? String, "Ein")
    }

    func testInputSelectionMarksSelectedRow() {
        launchDemo()
        app.buttons["Eingang"].tap()
        let spotify = app.buttons["Spotify"]
        XCTAssertTrue(spotify.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["AirPlay"].isSelected)
        spotify.tap()
        let value = NSPredicate(format: "value == 'Spotify'")
        expectation(for: value, evaluatedWith: app.buttons["Eingang"])
        waitForExpectations(timeout: 5)
    }

    // MARK: - Automated accessibility audits

    func testAuditControlScreen() throws {
        launchDemo()
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testAuditInputSheet() throws {
        launchDemo()
        app.buttons["Eingang"].tap()
        XCTAssertTrue(app.buttons["Spotify"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testAuditSettingsSheet() throws {
        launchDemo()
        app.buttons["Einstellungen"].tap()
        XCTAssertTrue(app.navigationBars["Einstellungen"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testAuditDiscoveryScreen() throws {
        app.launchArguments += ["-autoConnect", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["Netzwerk durchsuchen"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    private var auditTypes: XCUIAccessibilityAuditType {
        [.sufficientElementDescription, .hitRegion, .dynamicType, .textClipped, .trait, .elementDetection, .contrast]
    }

    /// System toolbar buttons ("Fertig", "Abbrechen"): the audit misreads their
    /// contrast on the translucent glass background (white on dark), and iOS caps
    /// their text size by design. Every other issue fails the test.
    /// Also: rows of system lists (Form/List) are pushed below the fold when the
    /// audit enlarges the text, which it reports as "partially unsupported"; system
    /// rows scale fully (checked at Accessibility XXXL). Same for elements already
    /// cut off by the window edge.
    private func ignoringSystemToolbarGlass(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
        print("AUDIT-ISSUE type=\(issue.auditType.rawValue) label=\(issue.element?.label ?? "nil") desc=\(issue.compactDescription)")
        if [.dynamicType, .textClipped].contains(issue.auditType), let frame = issue.element?.frame {
            if !app.windows.firstMatch.frame.contains(frame) { return true }
            let list = app.collectionViews.firstMatch
            if issue.auditType == .dynamicType, list.exists, list.frame.contains(frame) { return true }
        }
        return [.contrast, .dynamicType].contains(issue.auditType)
            && issue.element?.elementType == .button
            && ["Fertig", "Abbrechen"].contains(issue.element?.label ?? "")
    }
}
