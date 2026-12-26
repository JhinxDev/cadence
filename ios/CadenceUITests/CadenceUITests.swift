import XCTest

/// Walks the app against the bundled demo server. Every step saves a screenshot.
@MainActor
final class CadenceUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private var shots = 0
    private var prefix = ""

    // MARK: - Tests

    func testHomeDiscoverAndMix() {
        launch("home", ["--demo-mode"])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Quick picks"].exists)
        XCTAssertTrue(element("home.continue").waitForExistence(timeout: 10))
        capture("home")
        app.swipeUp()
        capture("home-shelves")
        reveal(element("home.stats"))
        capture("home-bottom")
        element("home.stats").tap()
        XCTAssertTrue(element("stats.chart").waitForExistence(timeout: 10))
        capture("stats")
        app.swipeUp()
        capture("stats-top")

        tab("Home")
        tab("Home")
        reveal(element("mood.Chill"), upwards: false)
        tap("mood.Chill")
        XCTAssertTrue(element("mood.Chill").isSelected)
        capture("home-chill")

        tab("Discover")
        XCTAssertTrue(element("discover.lead").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["New releases"].waitForExistence(timeout: 10))
        capture("discover")
        app.swipeUp()
        capture("discover-radio")
        reveal(element("discover.lead"), upwards: false)
        tap("discover.lead")
        XCTAssertTrue(element("mix.newVersion").waitForExistence(timeout: 10))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: 10))
        capture("mix")
        let before = firstSongRow().identifier
        tap("mix.newVersion")
        wait(for: "identifier != %@", before, on: firstSongRow())
        capture("mix-new-version")

        app.navigationBars.buttons.firstMatch.tap()
        reveal(element("release.ext:deezer-album:9004"))
        tap("release.ext:deezer-album:9004")
        XCTAssertTrue(element("album.save").waitForExistence(timeout: 10))
        capture("catalog-album")
    }

    func testLibraryAlbumArtistAndDownloads() {
        launch("library", ["--demo-mode"])
        tab("Library")
        XCTAssertTrue(element("library.liked").waitForExistence(timeout: 15))
        capture("playlists")

        tap("library.albums")
        XCTAssertTrue(element("album.tile.alb-1").waitForExistence(timeout: 10))
        capture("albums")
        tap("album.tile.alb-1")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: 10))
        XCTAssertFalse(
            element("song.row.demo-lib-1").label.contains("Marlow Vey"), "The album's artist is not repeated"
        )
        capture("album")
        tap("list.download")
        tap("album.artist")
        XCTAssertTrue(app.staticTexts["Your songs"].waitForExistence(timeout: 10))
        capture("artist")
        app.swipeUp()
        app.swipeUp()
        capture("artist-releases")

        tab("Library")
        tap("library.artists")
        XCTAssertTrue(element("artist.row.Ines Calder").waitForExistence(timeout: 10))
        capture("artists")
        tap("library.songs")
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: 10))
        capture("songs")
        wait(for: "isHittable == true", on: element("library.downloads"))
        tap("library.downloads")
        XCTAssertTrue(element("downloads.group.album:alb-1").waitForExistence(timeout: 15))
        wait(for: "label CONTAINS %@", "5 of 5", on: element("downloads.group.album:alb-1"), timeout: 30)
        capture("downloads")
        reveal(element("downloads.removeAll"))
        tap("downloads.removeAll")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        capture("downloads-confirm")
        app.alerts.buttons["Remove all"].tap()
        XCTAssertTrue(app.staticTexts["No downloads"].waitForExistence(timeout: 10))
    }

    func testPlaylists() {
        launch("playlists", ["--demo-mode"])
        tab("Library")
        tap("library.newPlaylist")
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Road")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(element("playlist.row.Road").waitForExistence(timeout: 10))

        tap("playlist.row.Morning Drive")
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: 10))
        capture("playlist")
        let original = songRowOrder()
        firstSongRow().press(forDuration: 1.2)
        app.buttons["Remove from playlist"].tap()
        // Straight away: the message closes by itself after a few seconds.
        tap("message.undo")
        wait(for: "identifier == %@", original[0], on: firstSongRow())
        XCTAssertEqual(songRowOrder(), original)

        // Once more, to look at the message.
        firstSongRow().press(forDuration: 1.2)
        app.buttons["Remove from playlist"].tap()
        XCTAssertTrue(element("message.bar").waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(
            element("message.bar").frame.maxY, app.tabBars.buttons["Library"].frame.minY,
            "The message sits above the tab bar"
        )
        wait(for: "identifier != %@", original[0], on: firstSongRow())
        capture("playlist-removed")

        tap("playlist.add")
        XCTAssertTrue(app.navigationBars["Add songs"].waitForExistence(timeout: 5))
        capture("playlist-add")
    }

    func testProbeDrag() {
        launch("probe", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        tap("miniplayer.open")
        XCTAssertTrue(element("player.title").waitForExistence(timeout: 10))
        capture("now-playing")

        // This song is liked in the demo library: unlike it, then like it again.
        let like = element("player.like")
        XCTAssertEqual(like.label, "Remove like")
        like.tap()
        wait(for: "label == %@", "Like", on: like)
        like.tap()
        wait(for: "label == %@", "Remove like", on: like)
        tap("player.repeat")
        tap("player.shuffle")
        tap("player.shuffle")

        tap("player.sleep")
        app.buttons["15 minutes"].tap()
        wait(for: "label == %@", "Sleep timer on", on: element("player.sleep"))
        capture("now-playing-liked-timer")

        tap("player.lyrics")
        let lines = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'lyrics.line.'"))
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: 10))
        lines.element(boundBy: 3).tap()
        wait(for: "isSelected == true", on: lines.element(boundBy: 3))
        capture("lyrics")
        tap("lyrics.done")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element("player.playPause").waitForExistence(timeout: 5))
        capture("now-playing-landscape")
        XCUIDevice.shared.orientation = .portrait

        tap("player.next")
        wait(for: "label != %@", "Paper Lanterns", on: element("player.title"))
        tap("player.previous")

        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: 10))
        tap("queue.edit")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: 5))
        let middle = CGVector(dx: 0.5, dy: 0.5)
        var kept = 0
        for round in 1...22 {
            let before = queueOrder()
            handles.element(boundBy: 0).coordinate(withNormalizedOffset: middle).press(
                forDuration: 0.6,
                thenDragTo: handles.element(boundBy: 2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
                withVelocity: .slow, thenHoldForDuration: 1
            )
            let lifted = Date().timeIntervalSince1970
            Thread.sleep(forTimeInterval: 1)
            let after = queueOrder()
            if after != before { kept += 1 }
            print("PROBE \(round) \(after != before ? "kept" : "LOST") lifted \(lifted) \(before.map { $0.suffix(1) }) \(after.map { $0.suffix(1) })")
        }
        print("PROBE kept \(kept) of 22")
    }

    func testPlayerQueueAndLyrics() {
        launch("player", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        tap("miniplayer.open")
        XCTAssertTrue(element("player.title").waitForExistence(timeout: 10))
        capture("now-playing")

        // This song is liked in the demo library: unlike it, then like it again.
        let like = element("player.like")
        XCTAssertEqual(like.label, "Remove like")
        like.tap()
        wait(for: "label == %@", "Like", on: like)
        like.tap()
        wait(for: "label == %@", "Remove like", on: like)
        tap("player.repeat")
        tap("player.shuffle")
        tap("player.shuffle")

        tap("player.sleep")
        app.buttons["15 minutes"].tap()
        wait(for: "label == %@", "Sleep timer on", on: element("player.sleep"))
        capture("now-playing-liked-timer")

        tap("player.lyrics")
        let lines = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'lyrics.line.'"))
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: 10))
        lines.element(boundBy: 3).tap()
        wait(for: "isSelected == true", on: lines.element(boundBy: 3))
        capture("lyrics")
        tap("lyrics.done")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element("player.playPause").waitForExistence(timeout: 5))
        capture("now-playing-landscape")
        XCUIDevice.shared.orientation = .portrait

        tap("player.next")
        wait(for: "label != %@", "Paper Lanterns", on: element("player.title"))
        tap("player.previous")

        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: 10))
        let original = queueOrder()
        XCTAssertGreaterThanOrEqual(original.count, 3)
        capture("queue")

        tap("queue.edit")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: 5))
        // Slowly and with a rest at the end: the list only takes a row once the others made room.
        let middle = CGVector(dx: 0.5, dy: 0.5)
        handles.element(boundBy: 0).coordinate(withNormalizedOffset: middle).press(
            forDuration: 0.6,
            thenDragTo: handles.element(boundBy: 2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
            withVelocity: .slow, thenHoldForDuration: 1
        )
        tap("queue.edit")
        let moved = queueOrder()
        XCTAssertNotEqual(moved, original, "Dragging changes the order")
        XCTAssertEqual(moved.first, original[1], "The first song moved further down")
        XCTAssertEqual(Set(moved), Set(original))
        capture("queue-reordered")

        tap("queue.clear")
        XCTAssertTrue(element("queue.empty").waitForExistence(timeout: 5))
        capture("queue-cleared")
        tap("queue.undo")
        XCTAssertTrue(app.buttons[moved[0]].waitForExistence(timeout: 5))
        XCTAssertEqual(queueOrder(), moved, "Undo brings the queue back")
    }

    func testPlayNextPutsTheSongNext() {
        launch("playnext", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        let rows = songRows()
        let fourth = rows.element(boundBy: 3)
        reveal(fourth)
        let wanted = fourth.identifier.replacingOccurrences(of: "song.row.", with: "queue.row.")
        fourth.press(forDuration: 1.2)
        app.buttons["Play next"].tap()
        XCTAssertTrue(element("message.bar").waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(
            element("message.bar").frame.maxY, element("miniplayer.open").frame.minY,
            "The message sits above the mini player"
        )
        capture("play-next")
        tap("miniplayer.open")
        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: 10))
        XCTAssertEqual(queueOrder().first, wanted)
        capture("queue")
    }

    /// One clean picture of each page for the README and the website, with a song a third played.
    func testReadmePictures() {
        launch("readme", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        tap("miniplayer.open")
        let scrubber = element("player.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10))
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.5)).tap()
        wait(for: "value != %@", "0:00 of 3:24", on: scrubber)
        picture("now-playing")
        tap("player.lyrics")
        let lines = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'lyrics.line.'"))
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: 10))
        picture("lyrics")
        tap("lyrics.done")
        tap("player.close")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: 10))
        picture("album")

        tab("Library")
        XCTAssertTrue(element("album.tile.alb-1").waitForExistence(timeout: 10))
        picture("library-albums")
        tab("Home")
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: 20))
        picture("home")
        tab("Discover")
        XCTAssertTrue(element("discover.lead").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["New releases"].waitForExistence(timeout: 10))
        picture("discover")
        tap("discover.lead")
        XCTAssertTrue(element("mix.newVersion").waitForExistence(timeout: 10))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: 10))
        picture("mix")
        tab("Home")
        reveal(element("home.stats"))
        tap("home.stats")
        XCTAssertTrue(element("stats.chart").waitForExistence(timeout: 10))
        picture("stats")
    }

    func testSearch() {
        launch("search", ["--demo-mode"])
        tab("Search")
        XCTAssertTrue(app.staticTexts["Recent searches"].waitForExistence(timeout: 10))
        capture("idle")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Marlow")
        XCTAssertTrue(element("search.artist.Marlow Vey").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Top result"].exists)
        capture("results")
        field.buttons["Clear text"].tap()
        field.typeText("Calla")
        XCTAssertTrue(element("search.artist.Calla Moreau").waitForExistence(timeout: 10))
        XCTAssertFalse(element("search.artist.Marlow Vey").exists, "Old results are gone")
        capture("results-catalog")
    }

    func testSettingsHiddenAndSignOut() {
        launch("settings", ["--demo-mode"])
        XCTAssertTrue(app.staticTexts["Quick picks"].waitForExistence(timeout: 20))
        let row = firstSongRow()
        reveal(row)
        row.press(forDuration: 1.2)
        app.buttons["Don't play again"].tap()
        XCTAssertTrue(element("message.undo").waitForExistence(timeout: 5))
        capture("hidden-message")

        reveal(element("home.settings"), upwards: false)
        tap("home.settings")
        XCTAssertTrue(header("On this server").waitForExistence(timeout: 10))
        capture("settings")
        app.swipeUp()
        capture("settings-playback")
        reveal(element("settings.hidden"))
        tap("settings.hidden")
        let restore = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hidden.restore.'")).firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        capture("hidden")
        restore.tap()
        XCTAssertTrue(app.staticTexts["Nothing is hidden"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()

        reveal(element("settings.signOut"))
        tap("settings.signOut")
        XCTAssertTrue(app.buttons["Sign out and remove downloads"].waitForExistence(timeout: 5))
        capture("sign-out-confirm")
        // The row behind the dialog has the same name.
        let confirm = NSPredicate(format: "label == 'Sign out' AND identifier != 'settings.signOut'")
        app.buttons.matching(confirm).firstMatch.tap()
        XCTAssertTrue(element("signin.submit").waitForExistence(timeout: 10))
        XCTAssertFalse(element("miniplayer.open").exists)
    }

    func testSignIn() {
        launch("signin", [])
        XCTAssertTrue(element("signin.submit").waitForExistence(timeout: 20))
        capture("empty")
        tap("signin.server")
        element("signin.server").typeText("http://127.0.0.1:9")
        tap("signin.username")
        element("signin.username").typeText("someone")
        tap("signin.password")
        element("signin.password").typeText("wrong-password\n")
        XCTAssertTrue(element("signin.problem").waitForExistence(timeout: 30))
        capture("unreachable")
        tap("signin.demo")
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20))
    }

    func testLargeText() {
        launch("large", [
            "--demo-mode", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: 20))
        capture("home")
        app.swipeUp()
        capture("home-shelves")
        openAlbum()
        capture("album")
        reveal(element("song.row.demo-lib-1"))
        tap("song.row.demo-lib-1")
        capture("album-playing")
        tap("miniplayer.open")
        XCTAssertTrue(element("player.title").waitForExistence(timeout: 10))
        capture("now-playing")
    }

    func testPlainMusicServer() {
        launch("direct", ["--demo-direct"])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.tabBars.buttons["Discover"].exists)
        XCTAssertFalse(element("home.continue").exists)
        capture("home")
        app.swipeUp()
        capture("home-shelves")
        XCTAssertFalse(element("home.stats").exists)
        openAlbum()
        element("song.row.demo-lib-1").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Play next"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].exists)
        XCTAssertFalse(app.buttons["Don't play again"].exists)
        XCTAssertFalse(app.buttons["Delete from library"].exists)
        capture("song-menu")
        app.buttons["Play next"].tap()
        tab("Home")
        tab("Home")
        reveal(element("home.settings"), upwards: false)
        tap("home.settings")
        XCTAssertTrue(header("On this server").waitForExistence(timeout: 10))
        capture("settings")
        tab("Search")
        capture("search")
    }

    // MARK: - Helpers

    private func launch(_ name: String, _ arguments: [String]) {
        continueAfterFailure = false
        prefix = name
        app.launchArguments = arguments
        app.launch()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Form headers may be shown in capitals.
    private func header(_ title: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", title)).firstMatch
    }

    private func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let found = element(identifier)
        XCTAssertTrue(found.waitForExistence(timeout: 10), "No \(identifier)", file: file, line: line)
        found.tap()
    }

    private func tab(_ title: String) {
        let button = app.tabBars.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No tab \(title)")
        button.tap()
    }

    /// Scrolls until the element can be tapped.
    private func reveal(_ target: XCUIElement, upwards: Bool = true) {
        for _ in 0..<12 where !(target.exists && target.isHittable) {
            if upwards {
                app.swipeUp(velocity: .slow)
            } else {
                app.swipeDown(velocity: .slow)
            }
        }
    }

    private func openAlbum() {
        tab("Library")
        tap("library.albums")
        tap("album.tile.alb-1")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: 10))
    }

    private func songRows() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'song.row.'"))
    }

    private func firstSongRow() -> XCUIElement { songRows().firstMatch }

    private func songRowOrder() -> [String] { order(of: "song.row.") }

    /// The identifiers of the queue rows from top to bottom, without the playing one.
    private func queueOrder() -> [String] { order(of: "queue.row.") }

    private func order(of start: String) -> [String] {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", start))
        _ = rows.firstMatch.waitForExistence(timeout: 5)
        return rows.allElementsBoundByIndex
            .map { (id: $0.identifier, y: $0.frame.minY) }
            .sorted { $0.y < $1.y }
            .map(\.id)
    }

    private func wait(
        for format: String, _ value: String? = nil, on target: XCUIElement, timeout: TimeInterval = 10
    ) {
        let predicate = value.map { NSPredicate(format: format, $0) } ?? NSPredicate(format: format)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: target)
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "\(format) \(value ?? "")"
        )
    }

    private func capture(_ name: String) {
        shots += 1
        save(String(format: "%@-%02d-%@", prefix, shots, name))
    }

    /// A screenshot with a fixed name, for the README.
    private func picture(_ name: String) {
        save("readme-\(name)")
    }

    private func save(_ fileName: String) {
        // Let pushes and sheets finish, and covers arrive.
        Thread.sleep(forTimeInterval: 0.8)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["CADENCE_SCREENSHOT_DIR"], !directory.isEmpty {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(fileName).png")
            try? shot.pngRepresentation.write(to: url)
        }
    }
}
