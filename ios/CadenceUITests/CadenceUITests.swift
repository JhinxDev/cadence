import XCTest

/// How long to wait for something to appear. A shared build machine can stand still for half a
/// minute while the app itself keeps answering; a wait ends as soon as the thing is there.
private let patience: TimeInterval = 45

/// Walks the app against the bundled demo server. Every step saves a screenshot.
@MainActor
final class CadenceUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private var shots = 0
    private var prefix = ""

    // MARK: - Tests

    func testHomeDiscoverAndMix() {
        launch("home", ["--demo-mode"])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: patience))
        XCTAssertTrue(element("home.continue").waitForExistence(timeout: patience))
        capture("home")
        let finds = element("mix.tile.weekly-finds")
        reveal(finds)
        XCTAssertTrue(app.staticTexts["New music for you"].exists)
        capture("home-new-music")
        finds.tap()
        XCTAssertTrue(element("mix.schedule").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        capture("new-music-mix")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(app.staticTexts["Quick picks"])
        XCTAssertTrue(app.staticTexts["Quick picks"].exists)
        capture("home-shelves")
        reveal(element("home.stats"))
        capture("home-bottom")
        element("home.stats").tap()
        XCTAssertTrue(element("stats.chart").waitForExistence(timeout: patience))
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
        XCTAssertTrue(app.staticTexts["New music for you"].waitForExistence(timeout: patience))
        capture("discover")
        reveal(app.staticTexts["New releases"])
        XCTAssertTrue(app.staticTexts["New releases"].exists)
        app.swipeUp()
        capture("discover-radio")
        reveal(element("discover.lead"), upwards: false)
        tap("discover.lead")
        XCTAssertTrue(element("mix.newVersion").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        capture("mix")
        let before = firstSongRow().identifier
        tap("mix.newVersion")
        wait(for: "identifier != %@", before, on: firstSongRow())
        capture("mix-new-version")

        app.navigationBars.buttons.firstMatch.tap()
        reveal(element("release.ext:deezer-album:9004"))
        tap("release.ext:deezer-album:9004")
        XCTAssertTrue(element("album.save").waitForExistence(timeout: patience))
        capture("catalog-album")
    }

    func testLibraryAlbumArtistAndDownloads() {
        launch("library", ["--demo-mode"])
        tab("Library")
        XCTAssertTrue(element("library.liked").waitForExistence(timeout: patience))
        capture("playlists")

        tap("library.albums")
        XCTAssertTrue(element("album.tile.alb-1").waitForExistence(timeout: patience))
        capture("albums")
        tap("album.tile.alb-1")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: patience))
        XCTAssertFalse(
            element("song.row.demo-lib-1").label.contains("Marlow Vey"), "The album's artist is not repeated"
        )
        capture("album")
        tap("list.download")
        tap("album.artist")
        XCTAssertTrue(element("artist.radio").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        capture("artist")
        reveal(element("artist.allSongs"))
        tap("artist.allSongs")
        XCTAssertTrue(songCount("9 songs").waitForExistence(timeout: patience))
        capture("all-songs")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(app.staticTexts["Your songs"])
        XCTAssertTrue(app.staticTexts["Your songs"].exists)
        app.swipeUp()
        app.swipeUp()
        capture("artist-releases")

        tab("Library")
        tap("library.playlists")
        tap("library.liked")
        XCTAssertTrue(element("album.tile.alb-9").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        capture("liked")

        tab("Library")
        tap("library.artists")
        XCTAssertTrue(element("artist.row.Ines Calder").waitForExistence(timeout: patience))
        capture("artists")
        tap("library.songs")
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        capture("songs")
        wait(for: "isHittable == true", on: element("library.downloads"))
        tap("library.downloads")
        XCTAssertTrue(element("downloads.group.album:alb-1").waitForExistence(timeout: patience))
        wait(for: "label CONTAINS %@", "5 of 5", on: element("downloads.group.album:alb-1"), timeout: 30)
        capture("downloads")
        reveal(element("downloads.removeAll"))
        tap("downloads.removeAll")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: patience))
        capture("downloads-confirm")
        app.alerts.buttons["Remove all"].tap()
        XCTAssertTrue(app.staticTexts["No downloads"].waitForExistence(timeout: patience))
    }

    func testPlaylists() {
        launch("playlists", ["--demo-mode"])
        tab("Library")
        tap("library.newPlaylist")
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: patience))
        field.tap()
        field.typeText("Road")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(element("playlist.row.Road").waitForExistence(timeout: patience))

        tap("playlist.row.Morning Drive")
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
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
        XCTAssertTrue(element("message.bar").waitForExistence(timeout: patience))
        XCTAssertLessThanOrEqual(
            element("message.bar").frame.maxY, app.tabBars.buttons["Library"].frame.minY,
            "The message sits above the tab bar"
        )
        wait(for: "identifier != %@", original[0], on: firstSongRow())
        capture("playlist-removed")

        tap("playlist.add")
        XCTAssertTrue(app.navigationBars["Add songs"].waitForExistence(timeout: patience))
        capture("playlist-add")
    }

    func testPlayerQueueAndLyrics() {
        launch("player", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        tap("miniplayer.open")
        XCTAssertTrue(element("player.title").waitForExistence(timeout: patience))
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
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: patience))
        lines.element(boundBy: 3).tap()
        wait(for: "isSelected == true", on: lines.element(boundBy: 3))
        capture("lyrics")
        tap("lyrics.done")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element("player.playPause").waitForExistence(timeout: patience))
        capture("now-playing-landscape")
        XCUIDevice.shared.orientation = .portrait

        tap("player.next")
        wait(for: "label != %@", "Paper Lanterns", on: element("player.title"))
        tap("player.previous")

        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: patience))
        let original = queueOrder()
        XCTAssertGreaterThanOrEqual(original.count, 3)
        capture("queue")

        tap("queue.edit")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.firstMatch.waitForExistence(timeout: patience))
        // Slowly and with a rest at the end: the list only takes a row once the others made room.
        // iOS hands the row to its drag service. In a new simulator that takes up to two seconds to
        // start, and a drag that ends before is put back, so the first one may need a second try.
        let middle = CGVector(dx: 0.5, dy: 0.5)
        for _ in 0..<3 {
            handles.element(boundBy: 0).coordinate(withNormalizedOffset: middle).press(
                forDuration: 0.6,
                thenDragTo: handles.element(boundBy: 2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
                withVelocity: .slow, thenHoldForDuration: 1
            )
            Thread.sleep(forTimeInterval: 1)
            if queueOrder() != original { break }
        }
        tap("queue.edit")
        let moved = queueOrder()
        XCTAssertNotEqual(moved, original, "Dragging changes the order")
        XCTAssertEqual(moved.first, original[1], "The first song moved further down")
        XCTAssertEqual(Set(moved), Set(original))
        capture("queue-reordered")

        tap("queue.clear")
        XCTAssertTrue(element("queue.empty").waitForExistence(timeout: patience))
        capture("queue-cleared")
        tap("queue.undo")
        XCTAssertTrue(app.buttons[moved[0]].waitForExistence(timeout: patience))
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
        XCTAssertTrue(element("message.bar").waitForExistence(timeout: patience))
        XCTAssertLessThanOrEqual(
            element("message.bar").frame.maxY, element("miniplayer.open").frame.minY,
            "The message sits above the mini player"
        )
        capture("play-next")
        tap("miniplayer.open")
        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: patience))
        XCTAssertEqual(queueOrder().first, wanted)
        capture("queue")
    }

    func testLikingAnAlbumPutsItFirstUnderLiked() {
        launch("likes", ["--demo-mode"])
        tab("Library")
        tap("library.albums")
        tap("album.tile.alb-2")
        let heart = element("album.like")
        XCTAssertTrue(heart.waitForExistence(timeout: patience))
        XCTAssertEqual(heart.label, "Like album")
        heart.tap()
        wait(for: "label == %@", "Remove like", on: heart)
        capture("album-liked")

        tab("Library")
        tap("library.playlists")
        tap("library.liked")
        let newest = element("album.tile.alb-2")
        let older = element("album.tile.alb-9")
        XCTAssertTrue(newest.waitForExistence(timeout: patience))
        XCTAssertTrue(older.waitForExistence(timeout: patience))
        XCTAssertLessThan(newest.frame.minX, older.frame.minX, "The latest like comes first")
        capture("liked")

        app.buttons["See all, Albums"].tap()
        XCTAssertTrue(app.navigationBars["Liked albums"].waitForExistence(timeout: patience))
        capture("liked-albums")

        newest.press(forDuration: 1.2)
        app.buttons["Remove like"].tap()
        XCTAssertTrue(newest.waitForNonExistence(timeout: patience))
        // Straight away: the message closes by itself after a few seconds.
        tap("message.undo")
        XCTAssertTrue(newest.waitForExistence(timeout: patience))
    }

    func testPlayingEverythingByAnArtist() {
        launch("artist", ["--demo-mode"])
        openAlbum()
        tap("album.artist")
        XCTAssertTrue(element("artist.radio").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        tap("list.play")
        tap("miniplayer.open")
        // The most played comes first.
        wait(for: "label == %@", "Paper Lanterns", on: element("player.title"))
        tap("player.queue")
        XCTAssertTrue(element("queue.current").waitForExistence(timeout: patience))
        XCTAssertGreaterThanOrEqual(queueOrder().count, 5)
        capture("queue")

        tap("queue.clear")
        XCTAssertTrue(element("queue.empty").waitForExistence(timeout: patience))
        tap("queue.close")
        // The message about it lies over the player's buttons until it closes by itself.
        XCTAssertTrue(element("message.bar").waitForNonExistence(timeout: patience))
        tap("player.queue")
        XCTAssertTrue(element("queue.empty").waitForExistence(timeout: patience), "A cleared queue stays cleared")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queue.row.'"))
        XCTAssertFalse(rows.firstMatch.exists)
    }

    func testOpeningADiscoveryMix() {
        launch("newmusic", ["--demo-mode"])
        tab("Discover")
        let mix = element("mix.tile.weekly-finds")
        XCTAssertTrue(mix.waitForExistence(timeout: patience))
        mix.tap()
        let schedule = element("mix.schedule")
        XCTAssertTrue(schedule.waitForExistence(timeout: patience))
        XCTAssertEqual(schedule.label, "New every Monday")
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        XCTAssertFalse(element("mix.mode").exists, "New music only has no familiar version")
        tap("list.play")
        XCTAssertTrue(element("miniplayer.open").waitForExistence(timeout: patience))
        capture("mix")
    }

    /// One clean picture of each page for the README and the website, with a song a third played.
    func testReadmePictures() {
        launch("readme", ["--demo-mode"])
        openAlbum()
        tap("song.row.demo-lib-1")
        tap("miniplayer.open")
        let scrubber = element("player.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: patience))
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.5)).tap()
        wait(for: "value != %@", "0:00 of 3:24", on: scrubber)
        picture("now-playing")
        tap("player.lyrics")
        let lines = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'lyrics.line.'"))
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: patience))
        picture("lyrics")
        tap("lyrics.done")
        tap("player.close")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: patience))
        picture("album")
        tap("album.artist")
        XCTAssertTrue(element("artist.radio").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        picture("artist")

        tab("Library")
        XCTAssertTrue(element("album.tile.alb-1").waitForExistence(timeout: patience))
        picture("library-albums")
        tab("Home")
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: patience))
        picture("home")
        tab("Discover")
        XCTAssertTrue(app.staticTexts["New music for you"].waitForExistence(timeout: patience))
        XCTAssertTrue(element("discover.lead").waitForExistence(timeout: patience))
        picture("discover")
        tap("discover.lead")
        XCTAssertTrue(element("mix.newVersion").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        picture("mix")
        tab("Home")
        let finds = element("mix.tile.weekly-finds")
        reveal(finds)
        finds.tap()
        XCTAssertTrue(element("mix.schedule").waitForExistence(timeout: patience))
        XCTAssertTrue(firstSongRow().waitForExistence(timeout: patience))
        picture("new-music")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(element("home.stats"))
        tap("home.stats")
        XCTAssertTrue(element("stats.chart").waitForExistence(timeout: patience))
        picture("stats")
    }

    func testSearch() {
        launch("search", ["--demo-mode"])
        tab("Search")
        XCTAssertTrue(app.staticTexts["Recent searches"].waitForExistence(timeout: patience))
        capture("idle")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Marlow")
        XCTAssertTrue(element("search.artist.Marlow Vey").waitForExistence(timeout: patience))
        XCTAssertTrue(app.staticTexts["Top result"].exists)
        capture("results")
        field.buttons["Clear text"].tap()
        field.typeText("Calla")
        XCTAssertTrue(element("search.artist.Calla Moreau").waitForExistence(timeout: patience))
        XCTAssertFalse(element("search.artist.Marlow Vey").exists, "Old results are gone")
        capture("results-catalog")
    }

    func testSettingsHiddenAndSignOut() {
        launch("settings", ["--demo-mode"])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: patience))
        reveal(app.staticTexts["Quick picks"])
        let row = firstSongRow()
        reveal(row)
        row.press(forDuration: 1.2)
        app.buttons["Don't play again"].tap()
        XCTAssertTrue(element("message.undo").waitForExistence(timeout: patience))
        capture("hidden-message")

        reveal(element("home.settings"), upwards: false)
        tap("home.settings")
        XCTAssertTrue(header("On this server").waitForExistence(timeout: patience))
        capture("settings")
        app.swipeUp()
        capture("settings-playback")
        reveal(element("settings.hidden"))
        tap("settings.hidden")
        let restore = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hidden.restore.'")).firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: patience))
        capture("hidden")
        restore.tap()
        XCTAssertTrue(app.staticTexts["Nothing is hidden"].waitForExistence(timeout: patience))
        app.navigationBars.buttons.firstMatch.tap()

        reveal(element("settings.link.Privacy policy"))
        XCTAssertTrue(element("settings.link.Privacy policy").exists)
        XCTAssertTrue(element("settings.link.Help").exists)
        capture("settings-about")
        reveal(element("settings.signOut"), upwards: false)
        tap("settings.signOut")
        XCTAssertTrue(app.buttons["Sign out and remove downloads"].waitForExistence(timeout: patience))
        capture("sign-out-confirm")
        // The row behind the dialog has the same name.
        let confirm = NSPredicate(format: "label == 'Sign out' AND identifier != 'settings.signOut'")
        app.buttons.matching(confirm).firstMatch.tap()
        XCTAssertTrue(element("signin.submit").waitForExistence(timeout: patience))
        XCTAssertFalse(element("miniplayer.open").exists)
    }

    func testSignIn() {
        launch("signin", [])
        XCTAssertTrue(element("signin.submit").waitForExistence(timeout: patience))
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
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: patience))
    }

    func testLargeText() {
        launch("large", [
            "--demo-mode", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: patience))
        capture("home")
        app.swipeUp()
        capture("home-shelves")
        openAlbum()
        capture("album")
        reveal(element("song.row.demo-lib-1"))
        tap("song.row.demo-lib-1")
        capture("album-playing")
        tap("miniplayer.open")
        XCTAssertTrue(element("player.title").waitForExistence(timeout: patience))
        capture("now-playing")
    }

    func testPlainMusicServer() {
        launch("direct", ["--demo-direct"])
        XCTAssertTrue(app.staticTexts["Shortcuts"].waitForExistence(timeout: patience))
        XCTAssertFalse(app.tabBars.buttons["Discover"].exists)
        XCTAssertFalse(element("home.continue").exists)
        capture("home")
        app.swipeUp()
        capture("home-shelves")
        XCTAssertFalse(element("home.stats").exists)
        openAlbum()
        element("song.row.demo-lib-1").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Play next"].waitForExistence(timeout: patience))
        XCTAssertFalse(app.buttons["Save"].exists)
        XCTAssertFalse(app.buttons["Don't play again"].exists)
        XCTAssertFalse(app.buttons["Delete from library"].exists)
        capture("song-menu")
        app.buttons["Play next"].tap()
        tab("Home")
        tab("Home")
        reveal(element("home.settings"), upwards: false)
        tap("home.settings")
        XCTAssertTrue(header("On this server").waitForExistence(timeout: patience))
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
        XCTAssertTrue(found.waitForExistence(timeout: patience), "No \(identifier)", file: file, line: line)
        found.tap()
    }

    private func tab(_ title: String) {
        let button = app.tabBars.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: patience), "No tab \(title)")
        button.tap()
    }

    /// Scrolls until the element can be tapped.
    private func reveal(_ target: XCUIElement, upwards: Bool = true) {
        for _ in 0..<12 {
            if isInReach(target) { return }
            if upwards {
                app.swipeUp(velocity: .slow)
            } else {
                app.swipeDown(velocity: .slow)
            }
        }
    }

    /// The bars are see-through: an element behind one counts as hittable, but the bar takes the tap.
    private func isInReach(_ target: XCUIElement) -> Bool {
        guard target.exists, target.isHittable else { return false }
        let middle = target.frame.midY
        let title = app.navigationBars.firstMatch
        let tabs = app.tabBars.firstMatch
        return !(title.exists && middle < title.frame.maxY) && !(tabs.exists && middle > tabs.frame.minY)
    }

    private func openAlbum() {
        tab("Library")
        tap("library.albums")
        tap("album.tile.alb-1")
        XCTAssertTrue(element("song.row.demo-lib-1").waitForExistence(timeout: patience))
    }

    private func songRows() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'song.row.'"))
    }

    private func firstSongRow() -> XCUIElement { songRows().firstMatch }

    /// The line that sums up a list, like "9 songs, 30 minutes".
    private func songCount(_ start: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    private func songRowOrder() -> [String] { order(of: "song.row.") }

    /// The identifiers of the queue rows from top to bottom, without the playing one.
    private func queueOrder() -> [String] { order(of: "queue.row.") }

    private func order(of start: String) -> [String] {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", start))
        _ = rows.firstMatch.waitForExistence(timeout: patience)
        return rows.allElementsBoundByIndex
            .map { (id: $0.identifier, y: $0.frame.minY) }
            .sorted { $0.y < $1.y }
            .map(\.id)
    }

    private func wait(
        for format: String, _ value: String? = nil, on target: XCUIElement, timeout: TimeInterval = patience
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
