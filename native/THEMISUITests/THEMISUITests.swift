import XCTest

/// 1.17ds: screenshot pass + playback test on the GitHub macOS runner.
/// Defensive by design: a fresh simulator starts at the login screen,
/// so the test screenshots whatever it reaches and only asserts
/// playback when the player is actually open. A missing element never
/// fails the run -- the workflow runs this with continue-on-error, so
/// the IPA is safe either way. The screenshots are the deliverable.
///
/// Sign-in: tries the real "Continue with Google" flow first
/// (THEMIS_TEST_GOOGLE_USER / THEMIS_TEST_GOOGLE_PASSWORD), and falls
/// back to the username/password form (THEMIS_TEST_USER /
/// THEMIS_TEST_PASSWORD) when the Google creds are absent. Google may
/// challenge a datacenter sign-in; a challenge is screenshotted and
/// logged, never retried.
final class THEMISUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitFor(_ element: XCUIElement, timeout: TimeInterval = 20) -> Bool {
        element.waitForExistence(timeout: timeout)
    }

    /// The elapsed-time label on the player, e.g. "0:05".
    private func elapsedLabel() -> String? {
        let pattern = #"^\d+:\d{2}$"#
        for text in app.staticTexts.allElementsBoundByIndex {
            if text.label.range(of: pattern, options: .regularExpression) != nil {
                return text.label
            }
        }
        return nil
    }

    func testScreenshotsAndPlayback() {
        shot("01-launch")
        signInIfNeeded()
        completeOnboardingIfNeeded()
        guard waitFor(app.buttons["Search"], timeout: 30) else {
            // Still on login/onboarding: the launch screenshot is the
            // deliverable, and the app is alive.
            XCTAssertTrue(app.state == .runningForeground)
            return
        }
        shot("02-home")
        app.buttons["Search"].tap()
        _ = waitFor(app.buttons["Home"], timeout: 10)
        shot("03-search")
        searchForTemsIfPossible()
        openPlayerIfPossible()
        XCTAssertTrue(app.state == .runningForeground, "app must still be in the foreground")
    }


    /// iOS offers to save the password after a password sign-in. The
    /// system alert covers the tab bar, so dismiss it before proceeding.
    private func dismissSavePasswordIfNeeded() {
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 5) {
            print("[THEMIS-TEST] dismissing Save Password dialog")
            notNow.tap()
        }
    }

    // MARK: - Login

    private func signInIfNeeded() {
        // Already in? Nothing to do.
        if app.buttons["Search"].waitForExistence(timeout: 5) { return }
        if signInWithGoogleIfNeeded() { return }
        signInWithPasswordIfNeeded()
    }

    /// The real "Continue with Google" flow. Returns true when Home
    /// (the Search tab) appears afterwards.
    private func signInWithGoogleIfNeeded() -> Bool {
        let guser = ProcessInfo.processInfo.environment["THEMIS_TEST_GOOGLE_USER"] ?? ""
        let gpass = ProcessInfo.processInfo.environment["THEMIS_TEST_GOOGLE_PASSWORD"] ?? ""
        print("[THEMIS-TEST] google env present: \(!guser.isEmpty)")
        guard !guser.isEmpty, !gpass.isEmpty else { return false }
        let googleButton = app.buttons["Continue with Google"]
        guard googleButton.waitForExistence(timeout: 10) else {
            print("[THEMIS-TEST] Continue with Google button not found")
            return false
        }
        googleButton.tap()
        // The system consent sheet ("allow THEMIS to sign in with
        // Google?") may appear first; accept it.
        let consent = app.buttons["Continue"]
        if consent.waitForExistence(timeout: 5) { consent.tap() }
        // Google email field.
        let emailField = app.textFields.firstMatch
        guard emailField.waitForExistence(timeout: 20) else {
            print("[THEMIS-TEST] google email field never appeared")
            shot("google-no-email-field")
            return false
        }
        emailField.tap()
        emailField.typeText(guser)
        if app.buttons["Next"].exists {
            app.buttons["Next"].tap()
        }
        // Google password field. If it never appears, Google is
        // challenging the sign-in (verify-it's-you / 2FA / captcha);
        // screenshot it and stop -- the run still has the login shot.
        let passwordField = app.secureTextFields.firstMatch
        guard passwordField.waitForExistence(timeout: 20) else {
            print("[THEMIS-TEST] google password field never appeared (challenge?)")
            shot("google-challenge")
            return false
        }
        passwordField.tap()
        passwordField.typeText(gpass)
        if app.buttons["Next"].exists {
            app.buttons["Next"].tap()
        }
        let home = app.buttons["Search"].waitForExistence(timeout: 30)
        print("[THEMIS-TEST] Search appeared after google sign-in: \(home)")
        if !home { shot("google-after-signin") }
        dismissSavePasswordIfNeeded()
        return home
    }

    /// The "Use username & password" form. Returns nothing; the caller
    /// proceeds to onboarding/Home regardless.
    private func signInWithPasswordIfNeeded() {
        let user = ProcessInfo.processInfo.environment["THEMIS_TEST_USER"] ?? ""
        let pass = ProcessInfo.processInfo.environment["THEMIS_TEST_PASSWORD"] ?? ""
        print("[THEMIS-TEST] password env present: \(!user.isEmpty)")
        guard !user.isEmpty, !pass.isEmpty else { return }
        // The login is an email-code form by default; the test account is
        // a username/password account, so switch to that form first.
        let switchButton = app.buttons["Use username & password"]
        print("[THEMIS-TEST] use-password button exists: \(switchButton.exists)")
        if switchButton.exists { switchButton.tap() }
        let password = app.secureTextFields.firstMatch
        guard password.waitForExistence(timeout: 10) else {
            print("[THEMIS-TEST] password field never appeared")
            return
        }
        let username = app.textFields.firstMatch
        guard username.waitForExistence(timeout: 10) else {
            print("[THEMIS-TEST] username field never appeared")
            return
        }
        username.tap()
        username.typeText(user)
        password.tap()
        password.typeText(pass)
        // Submit with the form's primary "Sign in" button: the LAST button
        // with that label (the mode tab is the first).
        let signInButtons = app.buttons.matching(identifier: "Sign in")
        print("[THEMIS-TEST] sign-in buttons: \(signInButtons.count)")
        if signInButtons.count > 0 {
            signInButtons.element(boundBy: signInButtons.count - 1).tap()
        }
        let searchAppeared = app.buttons["Search"].waitForExistence(timeout: 30)
        print("[THEMIS-TEST] Search appeared after sign-in: \(searchAppeared)")
        dismissSavePasswordIfNeeded()
    }

    // MARK: - Onboarding (pick artists, continue)

    private func completeOnboardingIfNeeded() {
        // Onboarding is a LazyVGrid of artist Buttons (not List cells):
        // tap a few known artist names, then Start listening.
        guard app.staticTexts["Pick your artists"].waitForExistence(timeout: 5) else { return }
        let names = ["Tems", "Burna Boy", "Wizkid", "Davido", "Asake", "Rema",
                     "Drake", "Taylor Swift", "The Weeknd", "Beyoncé", "Ed Sheeran", "Coldplay"]
        var picked = 0
        for name in names {
            guard picked < 3 else { break }
            let b = app.buttons[name]
            if b.exists {
                b.tap()
                picked += 1
                print("[THEMIS-TEST] picked onboarding artist: \(name)")
            }
        }
        print("[THEMIS-TEST] onboarding picked: \(picked)")
        if picked >= 2 {
            let go = app.buttons["Start listening"]
            if go.waitForExistence(timeout: 5) { go.tap() }
        }
        _ = app.buttons["Search"].waitForExistence(timeout: 20)
    }

    // MARK: - Search

    private func searchForTemsIfPossible() {
        guard app.textFields.count > 0 else { return }
        let field = app.textFields.firstMatch
        guard field.waitForExistence(timeout: 10) else { return }
        field.tap()
        field.typeText("tems")
        sleep(5)
        // Dismiss the keyboard: it covers the lower result rows, and
        // a tap on a half-covered row never reaches the row Button.
        // The "Done" button floats over the results while typing.
        if app.buttons["Done"].exists {
            app.buttons["Done"].tap()
            sleep(1)
        } else {
            app.keyboards.buttons["Search"].tap()
            sleep(1)
        }
        _ = app.staticTexts["Songs"].waitForExistence(timeout: 10)
        shot("04-search-results")
    }

    // MARK: - Player + playback

    private func openPlayerIfPossible() {
        // Search results are TrackRow Buttons in a VStack, not List
        // cells -- the old cells check found nothing and the test never
        // tapped a song. Tap the first result by its title text (the
        // title sits inside the row Button, so tapping it plays it).
        // Try each result until the mini-player actually appears.
        // A tap on a half-covered row (keyboard up) never reaches the
        // row Button, so a tap alone proves nothing -- the mini-player
        // appearing is the proof the song loaded.
        let titles = ["Mine", "First", "Ice T", "Ready", "Tems"]
        var loaded = false
        for title in titles {
            let row = app.staticTexts[title]
            guard row.waitForExistence(timeout: 5) else { continue }
            print("[THEMIS-TEST] tapping search result: \(title)")
            row.tap()
            if app.buttons["Play or pause"].waitForExistence(timeout: 10) {
                loaded = true
                break
            }
            print("[THEMIS-TEST] no mini-player after tapping \(title), trying next")
        }
        guard loaded else {
            print("[THEMIS-TEST] no search result produced a mini-player")
            shot("04b-no-result-row")
            XCTFail("no search result produced a mini-player -- playback untested")
            return
        }
        // playSingle starts the track on its own -- it lands in the
        // mini-player and resolves. The old test waited for a "Play"
        // button that only exists on the full Now Playing screen, which
        // never opened, so playback was never observed.
        print("[THEMIS-TEST] mini-player appeared, opening full player")
        // Open the full Now Playing screen: tap the mini-player title
        // area, left of its play button. (The buttons win their own
        // taps, so the title area is the safe spot.)
        let f = app.buttons["Play or pause"].frame
        let tapX = (f.minX - 80) / app.frame.width
        let tapY = f.midY / app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: tapX, dy: tapY)).tap()
        // The full player's play button reads "Pause" while playing or
        // loading, "Play" only when paused.
        guard waitFor(app.buttons["Pause"], timeout: 20) else {
            print("[THEMIS-TEST] Pause button never appeared -- track not playing")
            shot("05c-not-playing")
            return
        }
        shot("05-player")
        // RULE: the position only moves when audio is CONFIRMED
        // playing, and the resolve on a datacenter runner can take
        // 10s+ (phone-first YouTube is bot-blocked, then the server
        // proxy). Poll up to 30s for the elapsed time to leave 0:00
        // instead of a fixed 6s sleep that fires while still loading.
        var played = false
        for _ in 0..<30 {
            if let t = elapsedLabel(), t != "0:00" {
                print("[THEMIS-TEST] elapsed time advancing: \(t)")
                played = true
                break
            }
            sleep(1)
        }
        XCTAssertTrue(played, "elapsed time must advance while playing")
        shot("06-playing")
        // NEXT: exactly one advance -- the title must change, and only
        // to the next track (the double-advance bug skips two).
        let titleBefore = nowPlayingTitle()
        if app.buttons["Next"].exists {
            app.buttons["Next"].tap()
            sleep(3)
            let titleAfter = nowPlayingTitle()
            print("[THEMIS-TEST] Next: \(titleBefore ?? "?") -> \(titleAfter ?? "?")")
            if let before = titleBefore, let after = titleAfter {
                XCTAssertNotEqual(before, after, "Next must change the track")
            }
            shot("07-next-track")
        }
        // AUTO-ADVANCE + CROSSFADE PATH: seek near the end of the
        // current track (90% across the scrubber) and verify the track
        // advances on its own -- the end observer / crossfade must
        // fire without a tap. A title change alone doesn't prove a
        // crossfade (a hard cut changes it too); the volume-overlap
        // check needs Player debug state, so this run proves the
        // advance path and no-stall, and the fade itself is checked
        // by ear on the phone build.
        // WAIT for the new track to actually be playing first: a
        // seek issued while the item is still loading is lost (the
        // UI position jumps but the playhead stays at 0:00), and the
        // 25s wait is then far too short for a 3-minute track.
        var playing = false
        for _ in 0..<20 {
            if let t = elapsedLabel(), t != "0:00" {
                playing = true
                break
            }
            sleep(1)
        }
        if playing, seekNearEnd() {
            // Confirm the seek landed: the elapsed label must jump
            // near the end (past 2:00 for a 3:34 track), not sit at
            // 0:00. If it didn't land, the seek was lost to loading.
            var landed = false
            for _ in 0..<5 {
                if let t = elapsedLabel(), t != "0:00", t > "2:00" {
                    print("[THEMIS-TEST] seek landed at \(t)")
                    landed = true
                    break
                }
                sleep(1)
            }
            XCTAssertTrue(landed, "seek must land near the end of the track")
            var advanced = false
            let current = nowPlayingTitle()
            for _ in 0..<30 {
                if let t = nowPlayingTitle(), t != current {
                    print("[THEMIS-TEST] auto-advanced to: \(t)")
                    advanced = true
                    break
                }
                sleep(1)
            }
            XCTAssertTrue(advanced, "track must advance on its own near the end")
            shot("08-auto-advance")
        } else {
            print("[THEMIS-TEST] skipped auto-advance check: track never confirmed playing after Next")
        }
        if app.buttons["Up next"].exists {
            app.buttons["Up next"].tap()
            sleep(2)
            shot("09-queue")
        }
    }

    /// The big title on the Now Playing screen.
    private func nowPlayingTitle() -> String? {
        // The title is the largest bold text on the screen; the
        // search-result titles are gone once the player is open.
        let texts = app.staticTexts.allElementsBoundByIndex
        for text in texts {
            let label = text.label
            if !label.isEmpty, !label.contains(":"),
               label != "Tems", label != "Home", label != "Search",
               label != "Library", label != "You", label != "Discover" {
                return label
            }
        }
        return nil
    }

    /// Tap the scrubber at 90% across to seek near the end of the
    /// track. The scrubber strip sits just above the elapsed-time
    /// row, so anchor on the elapsed label's frame.
    private func seekNearEnd() -> Bool {
        let pattern = #"^\d+:\d{2}$"#
        for text in app.staticTexts.allElementsBoundByIndex {
            if text.label.range(of: pattern, options: .regularExpression) != nil {
                let frame = text.frame
                let x = (frame.minX + app.frame.width * 0.9) / app.frame.width
                let y = (frame.minY - 22) / app.frame.height
                print("[THEMIS-TEST] seeking to 90% via scrubber")
                app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
                sleep(2)
                return true
            }
        }
        print("[THEMIS-TEST] no elapsed label found, cannot seek")
        return false
    }
}
