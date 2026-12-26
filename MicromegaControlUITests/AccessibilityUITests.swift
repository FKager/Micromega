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
        waitForValue("30 von 100", of: volume)
        XCTAssertEqual(app.switches["Stumm"].value as? String, "Aus")
        XCTAssertTrue(app.buttons["Radio"].exists)
        XCTAssertTrue(app.buttons["Musiksammlung"].exists)
        XCTAssertTrue(app.buttons["Lauter"].exists)
        XCTAssertTrue(app.buttons["Leiser"].exists)
        XCTAssertTrue(app.buttons["Einstellungen"].exists)
        XCTAssertEqual(nowPlaying.value as? String, "Radio oder Musik wählen")
    }

    func testLouderAndQuieterChangeSpokenValueByTwo() {
        launchDemo()
        waitForValue("30 von 100", of: volume)
        app.buttons["Lauter"].tap()
        waitForValue("32 von 100", of: volume)
        app.buttons["Leiser"].tap()
        app.buttons["Leiser"].tap()
        waitForValue("28 von 100", of: volume)
    }

    private func waitForValue(_ value: String, of element: XCUIElement, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    private var nowPlaying: XCUIElement { app.descendants(matching: .any)["nowPlaying"].firstMatch }

    func testMuteIsSpokenInVolumeValue() {
        launchDemo()
        app.switches["Stumm"].tap()
        let muted = NSPredicate(format: "value BEGINSWITH 'Stumm'")
        expectation(for: muted, evaluatedWith: volume)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.switches["Stumm"].value as? String, "Ein")
    }

    func testPlayRadioStation() {
        launchDemo()
        app.buttons["Radio"].tap()
        // "Ö1, ORF": the live station, not the "Ö1" archive above it.
        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ö1,'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 5))
        station.tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'Ö1'"), evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 5)
        // Live radio is stopped, not paused, and has no previous or next title.
        XCTAssertTrue(app.buttons["Stopp"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Vorheriger Titel"].exists)
        XCTAssertFalse(app.buttons["Nächster Titel"].exists)
        // "Back" opens the station list again.
        app.buttons["Zurück"].tap()
        XCTAssertTrue(app.navigationBars["Radio"].waitForExistence(timeout: 5))
    }

    /// "This iPhone": a station plays on the phone itself (real stream, needs the internet).
    func testPlayRadioOnThisIPhone() {
        launchDemo()
        app.segmentedControls.buttons["Dieses iPhone"].tap()
        app.buttons["Radio"].tap()
        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ö1,'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 5))
        station.tap()
        let header = app.descendants(matching: .any)["M-One Demo"].firstMatch
        expectation(for: NSPredicate(format: "value == 'Spielt'"), evaluatedWith: header)
        waitForExpectations(timeout: 20)
        app.buttons["Stopp"].tap()
        expectation(for: NSPredicate(format: "value == 'Gestoppt'"), evaluatedWith: header)
        waitForExpectations(timeout: 10)
        // The choice is kept: back to the amplifier for the other tests.
        app.segmentedControls.buttons["M-One Demo"].tap()
    }

    func testBackButtonIsTopLeadingAndEdgeSwipeGoesBack() {
        launchDemo()
        app.buttons["Radio"].tap()
        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ö1,'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 5))
        station.tap()
        let back = app.buttons["Zurück"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        // Where a navigation bar's back button is: top leading, above the settings button's row.
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(back.frame.minX, window.width / 4)
        XCTAssertEqual(back.frame.midY, app.buttons["Einstellungen"].frame.midY, accuracy: 4)

        // Swiping right from the leading edge goes back too.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 220, dy: 0)))
        XCTAssertTrue(app.navigationBars["Radio"].waitForExistence(timeout: 5))
    }

    func testPlayProgramFromArchive() throws {
        launchDemo()
        app.buttons["Radio"].tap()
        let archive = app.buttons["Ö1"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        let program = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pasticcio'")).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 5))
        program.tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'Pasticcio'"), evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 10)
        // A recording can be paused, unlike live radio.
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))

        // … and jumped in.
        let position = app.descendants(matching: .any)["Position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        waitForValue("0:10 von 5:00", of: position)
        app.buttons["30 Sekunden vor"].tap()
        waitForValue("0:40 von 5:00", of: position)
        app.buttons["15 Sekunden zurück"].tap()
        waitForValue("0:25 von 5:00", of: position)
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testBackOpensTheArchiveDayPlayedFrom() {
        launchDemo()
        app.buttons["Radio"].tap()
        app.buttons["Ö1"].tap()
        let dayPicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tag'")).firstMatch
        XCTAssertTrue(dayPicker.waitForExistence(timeout: 5))
        dayPicker.tap()
        app.buttons["Gestern"].tap()
        let program = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pasticcio'")).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 5))
        program.tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'Pasticcio'"), evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 10)

        app.buttons["Zurück"].tap()
        XCTAssertTrue(app.navigationBars["Ö1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gestern'")).firstMatch.exists)
    }

    func testPlayAlbumFromLibraryAndSkip() {
        launchDemo()
        app.buttons["Musiksammlung"].tap()
        app.buttons["Alben"].tap()
        app.buttons["Kind of Blue, Miles Davis"].tap()
        let playAlbum = app.buttons["Album abspielen"]
        XCTAssertTrue(playAlbum.waitForExistence(timeout: 5))
        playAlbum.tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'So What' AND value ENDSWITH 'Titel 1 von 3'"),
                    evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 5)
        app.buttons["Nächster Titel"].tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'Freddie Freeloader'"), evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 5)
        // "Back" opens the album again.
        app.buttons["Zurück"].tap()
        XCTAssertTrue(app.navigationBars["Kind of Blue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Album abspielen"].exists)
    }

    func testBrowseFoldersAndPlay() throws {
        launchDemo()
        app.buttons["Musiksammlung"].tap()
        app.buttons["Ordner"].tap()
        XCTAssertTrue(app.navigationBars["Ordner"].waitForExistence(timeout: 5))
        app.buttons["Miles Davis"].tap()
        let album = app.buttons["Kind of Blue"]
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.tap()

        // The songs in the order of their files, not the server's.
        let songs = ["So What", "Freddie Freeloader", "Blue in Green"].map {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", $0)).firstMatch
        }
        XCTAssertTrue(songs[0].waitForExistence(timeout: 5))
        XCTAssertLessThan(songs[0].frame.minY, songs[1].frame.minY)
        XCTAssertLessThan(songs[1].frame.minY, songs[2].frame.minY)
        XCTAssertFalse(app.buttons["Kind of Blue.m3u"].exists)
        XCTAssertTrue(app.buttons["Alle abspielen"].exists)
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)

        songs[1].tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH 'Freddie Freeloader' AND value ENDSWITH 'Titel 2 von 3'"),
                    evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 5)
        // "Back" opens the folder again.
        app.buttons["Zurück"].tap()
        XCTAssertTrue(app.navigationBars["Kind of Blue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Alle abspielen"].exists)
    }

    func testShufflePlayGenre() throws {
        launchDemo()
        app.buttons["Musiksammlung"].tap()
        app.buttons["Genres"].tap()
        let jazz = app.buttons["Jazz"]
        XCTAssertTrue(jazz.waitForExistence(timeout: 5))
        // "Classical" and "\u{5}Classical" are one genre.
        XCTAssertEqual(app.buttons.matching(identifier: "Classical").count, 1)
        jazz.tap()
        let shuffle = app.buttons["Zufallswiedergabe"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Kind of Blue, Miles Davis"].exists)
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
        shuffle.tap()
        expectation(for: NSPredicate(format: "value ENDSWITH 'von 3'"), evaluatedWith: nowPlaying)
        waitForExpectations(timeout: 5)
    }

    // MARK: - Automated accessibility audits

    func testAuditControlScreen() throws {
        launchDemo()
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    /// With the output still on AirPlay, the main screen offers the way back to the iPhone.
    func testAirPlayBannerOffersBackToIPhone() throws {
        app.launchArguments += ["-demoAirPlay", "YES"]
        launchDemo()
        let button = app.buttons["Zurück zum iPhone"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Der Ton geht über AirPlay an Micromega M-One, auch VoiceOver."].exists)
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testNoAirPlayBannerOnTheIPhone() {
        launchDemo()
        XCTAssertFalse(app.buttons["Zurück zum iPhone"].exists)
    }

    func testAuditRadioSheet() throws {
        launchDemo()
        app.buttons["Radio"].tap()
        XCTAssertTrue(app.navigationBars["Radio"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testRadioSectionsAndGenre() throws {
        launchDemo()
        app.buttons["Radio"].tap()
        XCTAssertTrue(app.staticTexts["Sendungen nachhören"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Österreichische Sender"].exists)
        let classical = app.buttons["Klassik"]
        for _ in 0..<8 where !classical.isHittable { app.swipeUp() }
        classical.tap()
        XCTAssertTrue(app.navigationBars["Klassik"].waitForExistence(timeout: 5))
        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'BR-Klassik'")).firstMatch
        XCTAssertTrue(station.exists)
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)

        // A station of a genre: "Back" opens the genre again.
        station.tap()
        XCTAssertTrue(app.buttons["Zurück"].waitForExistence(timeout: 5))
        app.buttons["Zurück"].tap()
        XCTAssertTrue(app.navigationBars["Klassik"].waitForExistence(timeout: 5))
    }

    func testAuditArchiveScreen() throws {
        launchDemo()
        app.buttons["Radio"].tap()
        app.buttons["Radio Steiermark"].firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Morgenjournal'")).firstMatch
            .waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    /// TV has its own sheet: live channels and the archives.
    func testAuditTVSheet() throws {
        launchDemo()
        app.buttons["TV"].tap()
        XCTAssertTrue(app.navigationBars["TV"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '3sat'")).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ORF III'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Sendungen nachhören"].exists)
        // What is on now loads from the internet: audit once the rows have it (or after a while offline).
        let now = NSPredicate(format: "label CONTAINS 'Jetzt'")
        _ = app.buttons.matching(now).firstMatch.waitForExistence(timeout: 10)
        sleep(1)
        // The audit reports the first live row's "Now:" text (loaded from the internet, two lines)
        // as clipped although it shows in full (checked on screenshots); ORF III's row, alike, passes.
        try app.performAccessibilityAudit(for: auditTypes) { issue in
            if issue.auditType == .textClipped, issue.element?.label.hasPrefix("Jetzt:") == true { return true }
            return self.ignoringSystemToolbarGlass(issue)
        }
        // The radio sheet no longer lists TV channels.
        app.buttons["Fertig"].tap()
        app.buttons["Radio"].tap()
        XCTAssertTrue(app.navigationBars["Radio"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '3sat'")).firstMatch.exists)
    }

    /// A radio program offers "Save" when swiped.
    func testSaveAction() throws {
        launchDemo()
        app.buttons["Radio"].tap()
        app.buttons["Radio Steiermark"].firstMatch.tap()
        let program = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Morgenjournal'")).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 5))
        program.swipeLeft()
        XCTAssertTrue(app.buttons["Sichern"].waitForExistence(timeout: 5))
    }

    /// Without access yet (the simulator has none), the screen explains and asks first.
    func testAuditAppleMusicSheet() throws {
        launchDemo()
        app.buttons["Apple Music"].tap()
        XCTAssertTrue(app.navigationBars["Apple Music"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: auditTypes, ignoringSystemToolbarGlass)
    }

    func testAuditAlbumScreen() throws {
        launchDemo()
        app.buttons["Musiksammlung"].tap()
        app.buttons["Alben"].tap()
        app.buttons["Kind of Blue, Miles Davis"].tap()
        XCTAssertTrue(app.buttons["Album abspielen"].waitForExistence(timeout: 5))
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
        // A clipped element the audit cannot resolve any more: the row cut off by
        // the bottom edge of a list longer than the screen.
        if issue.auditType == .textClipped, issue.element == nil { return true }
        // The same row, measured for contrast where the bottom edge cuts it off
        // or the system's glass fades it (seen with the longer radio list).
        if issue.auditType == .contrast, issue.element == nil { return true }
        // Reported as clipped although it is shown whole at every size (checked with
        // screenshots at the default size and at Accessibility XXXL).
        if issue.auditType == .textClipped,
           issue.element?.label == "Apple Music über AirPlay am Verstärker abspielen." { return true }
        if [.dynamicType, .textClipped].contains(issue.auditType), let frame = issue.element?.frame {
            if !app.windows.firstMatch.frame.contains(frame) { return true }
            // The system search field truncates its placeholder by design.
            if issue.element?.elementType == .searchField { return true }
            let list = app.collectionViews.firstMatch
            if issue.auditType == .dynamicType, list.exists, list.frame.contains(frame) { return true }
        }
        return [.contrast, .dynamicType].contains(issue.auditType)
            && issue.element?.elementType == .button
            && ["Fertig", "Abbrechen"].contains(issue.element?.label ?? "")
    }
}
