import XCTest

/// Taps through the real app on a clean, throw-away workspace (launch argument `-uitest`): no real data, no Keychain, no network.
/// Labels are the English ones, so the app is launched in English.
final class NexioSocialAIUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func launch(fresh: Bool = false, largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + (fresh ? ["-uitest-fresh"] : [])
            + (largestText ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 15) || fresh, "the app reaches its main screen")
        return app
    }

    @MainActor
    private func openSettingsRow(_ app: XCUIApplication, _ title: String) {
        app.buttons["Settings"].firstMatch.tap()
        let row = app.buttons[title].firstMatch
        if !row.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(title) is listed in Settings")
        row.tap()
    }

    // MARK: First run

    @MainActor
    func testFirstRunWalksThroughOnboardingToTheMainScreen() throws {
        let app = launch(fresh: true)
        XCTAssertTrue(app.staticTexts["Your data stays on this phone"].waitForExistence(timeout: 15), "the welcome step shows")
        let next = app.buttons["Next"]
        for _ in 0..<3 where next.exists { next.tap() }
        let start = app.buttons["Get started"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "the last step offers Get started")
        start.tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10), "after onboarding the five tabs appear")
    }

    // MARK: Tabs

    @MainActor
    func testEveryTabOpens() throws {
        let app = launch()
        for (tab, title) in [("Agents", "AI Agents"), ("Calendar", "Content Calendar"), ("Video", "Video Studio"), ("Analytics", "Analytics"), ("Home", "Dashboard")] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5) || app.staticTexts[title].waitForExistence(timeout: 2), "\(tab) opens \(title)")
        }
    }

    // MARK: Settings screens

    @MainActor
    func testBackupScreenKeepsCreateDisabledUntilThePassphraseIsValid() throws {
        let app = launch()
        openSettingsRow(app, "Data & Migration")
        XCTAssertTrue(app.navigationBars["Backup & restore"].waitForExistence(timeout: 5))
        let create = app.buttons["Create backup"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(create.isEnabled, "no passphrase yet")

        let fields = app.secureTextFields
        XCTAssertGreaterThanOrEqual(fields.count, 2)
        fields.element(boundBy: 0).tap(); fields.element(boundBy: 0).typeText("short")
        fields.element(boundBy: 1).tap(); fields.element(boundBy: 1).typeText("short")
        XCTAssertFalse(create.isEnabled, "fewer than 8 characters is refused")

        fields.element(boundBy: 0).tap(); fields.element(boundBy: 0).typeText("-and-longer")
        fields.element(boundBy: 1).tap(); fields.element(boundBy: 1).typeText("-different")
        XCTAssertFalse(create.isEnabled, "passphrases that differ are refused")
    }

    @MainActor
    func testMigrationScreenOffersBothRolesAndNeverStartsOnItsOwn() throws {
        let app = launch()
        openSettingsRow(app, "Data & Migration")
        let move = app.buttons["Move to another phone"].firstMatch
        if !move.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        move.tap()
        XCTAssertTrue(app.buttons["Show QR code and send"].waitForExistence(timeout: 5), "the old phone's choice")
        XCTAssertTrue(app.buttons["Scan the QR code"].exists, "the new phone's choice")
        XCTAssertFalse(app.progressIndicators.firstMatch.exists, "nothing is running until a choice is made")
    }

    @MainActor
    func testAddingAProviderListsItAndKeepsTheKeyMasked() throws {
        let app = launch()
        openSettingsRow(app, "API Manager")
        XCTAssertTrue(app.staticTexts["No providers yet"].waitForExistence(timeout: 5))
        app.buttons["Add provider"].firstMatch.tap()

        let key = app.secureTextFields["Paste key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.tap(); key.typeText("sk-test-not-a-real-key")
        app.buttons["Add"].firstMatch.tap()

        XCTAssertTrue(app.staticTexts["Anthropic Claude"].firstMatch.waitForExistence(timeout: 5), "the provider appears in the list")
        XCTAssertFalse(app.staticTexts["sk-test-not-a-real-key"].exists, "the key is never shown in the list")
    }

    @MainActor
    func testAnAddressThatIsNotHttpsIsRefused() throws {
        let app = launch()
        openSettingsRow(app, "API Manager")
        app.buttons["Add provider"].firstMatch.tap()
        let address = app.textFields.element(boundBy: 1)
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("http://insecure.example.com")
        let key = app.secureTextFields["Paste key"]
        key.tap(); key.typeText("sk-test")
        app.buttons["Add"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'https'")).firstMatch.waitForExistence(timeout: 5), "plain http is refused with an explanation")
    }

    @MainActor
    func testSecurityCenterOpensAndNamesWhatItDoesNotClaim() throws {
        let app = launch()
        openSettingsRow(app, "Security Center")
        XCTAssertTrue(app.navigationBars["Security Center"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'certified by Apple' OR label CONTAINS[c] 'guaranteed secure'")).firstMatch.exists)
    }

    // MARK: Video

    @MainActor
    func testANewPhotoVideoProjectCanBeCreatedAndOpened() throws {
        let app = launch()
        app.tabBars.buttons["Video"].tap()
        app.buttons["New project"].tap()
        app.buttons["Photo video"].tap()
        XCTAssertTrue(app.staticTexts["Photos, in order"].waitForExistence(timeout: 8) || app.buttons["Choose photos"].waitForExistence(timeout: 2), "the photo editor opens")
    }

    @MainActor
    func testANewAiVideoProjectShowsTheSceneStudio() throws {
        let app = launch()
        app.tabBars.buttons["Video"].tap()
        app.buttons["New project"].tap()
        app.buttons["AI video"].tap()
        // The scene list sits below the presenter and product rows; a list only builds the rows on screen, so scroll down to it.
        XCTAssertTrue(app.staticTexts["Project"].waitForExistence(timeout: 8) || app.buttons["Generate video"].waitForExistence(timeout: 2))
        for _ in 0..<6 where !app.buttons["Add a scene"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Add a scene"].waitForExistence(timeout: 3), "the scene list offers Add a scene")
        app.buttons["Add a scene"].tap()
        XCTAssertTrue(app.staticTexts["Scene 1"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Generate clip"].exists)
        XCTAssertFalse(app.buttons["Generate clip"].isEnabled, "an empty scene cannot be generated")
    }

    @MainActor
    func testTheAiDirectorNeedsAnInstructionBeforeItCanRun() throws {
        let app = launch()
        app.tabBars.buttons["Video"].tap()
        app.buttons["New project"].tap()
        app.buttons["AI video"].tap()
        let run = app.buttons["Edit with AI"]
        for _ in 0..<8 where !run.exists { app.swipeUp() }
        XCTAssertTrue(run.exists, "the AI director section is on the project screen")
        XCTAssertFalse(run.isEnabled, "nothing can run without an instruction")
    }

    // MARK: Largest text

    @MainActor
    func testTheMainControlsStayReachableAtTheLargestTextSize() throws {
        let app = launch(largestText: true)
        for tab in ["Agents", "Calendar", "Video", "Analytics", "Home"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists, "\(tab) tab exists at the largest text size")
        }
        openSettingsRow(app, "Data & Migration")
        let create = app.buttons["Create backup"]
        for _ in 0..<4 where !create.exists { app.swipeUp() }
        XCTAssertTrue(create.exists, "Create backup can still be reached by scrolling")
        XCTAssertGreaterThan(create.frame.width, 40, "its label is not squeezed to nothing")
    }
}
