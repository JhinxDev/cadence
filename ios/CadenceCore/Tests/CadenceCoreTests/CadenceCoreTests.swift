import XCTest
@testable import CadenceCore

final class CadenceCoreTests: XCTestCase {
    func testSubsonicMD5TokenMatchesSpec() {
        let token = OpenSubsonicClient.makeAuthToken(password: "sesame", salt: "c19b2d")
        XCTAssertEqual(token.count, 32)
        XCTAssertEqual(token, "26719a1196d2a940705a59634eb18eab")
    }

    func testQueueEngineInfiniteRadioLowWatermarkAndSave() {
        var queue = QueueEngine()
        let initial = DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks
        queue.load(tracks: initial, startAt: 0, radioSessionId: "rad-1", radioMode: .balanced)

        XCTAssertEqual(queue.currentTrack?.id, "demo-lib-1")
        XCTAssertFalse(queue.shouldFetchMoreRadio(lowWatermark: 3))

        _ = queue.jump(to: 5)
        XCTAssertTrue(queue.shouldFetchMoreRadio(lowWatermark: 3))

        queue.markTrackSaved(extId: "ext:deezer:2001", navidromeId: "nav-999")
        let saved = queue.tracks.first { $0.id == "ext:deezer:2001" }
        XCTAssertEqual(saved?.inLibrary, true)
        XCTAssertEqual(saved?.isPreview, false)
        XCTAssertEqual(saved?.navidromeId, "nav-999")
    }

    func testQueueEngineMoveAndRemoveUpcoming() {
        var queue = QueueEngine()
        queue.load(tracks: DemoCatalog.libraryTracks, startAt: 0)
        XCTAssertEqual(queue.upNextTracks.count, 3)

        queue.removeUpcoming(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(queue.upNextTracks.map(\.id), ["demo-lib-3", "demo-lib-4"])

        queue.moveUpcoming(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(queue.upNextTracks.map(\.id), ["demo-lib-4", "demo-lib-3"])
    }

    func testCadenceURLNormalizationAndTokenResolution() {
        XCTAssertEqual(
            CadenceAPIClient.normalizedBaseURL("music.example.com/"),
            "https://music.example.com"
        )
        let client = CadenceAPIClient()
        let acct = UserAccount(serverURL: "https://cadence.example.com", username: "listener", password: "pw", bearerToken: "tok123")
        let resolved = client.resolveURL(account: acct, rawPathOrURL: "/api/v1/artwork/cov-1")
        XCTAssertEqual(resolved?.absoluteString, "https://cadence.example.com/api/v1/artwork/cov-1?token=tok123")
    }

    func testQueueEngineAttachRadioAndShuffle() {
        var queue = QueueEngine()
        queue.load(tracks: [DemoCatalog.libraryTracks[0]], startAt: 0)
        queue.attachRadio(sessionId: "rad-2", mode: .discover, upcomingTracks: DemoCatalog.libraryTracks)
        XCTAssertEqual(queue.radioSessionId, "rad-2")
        XCTAssertEqual(queue.currentTrack?.id, "demo-lib-1")
        XCTAssertFalse(queue.upNextTracks.contains { $0.id == "demo-lib-1" })

        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.currentTrack?.id, "demo-lib-1")
    }

    func testSearchSuggestionsDecoding() throws {
        let json = """
        {
          "query": "Zaho",
          "suggestions": ["Zaho", "Zaho - Iceberg"],
          "top_tracks": [],
          "top_artists": []
        }
        """
        let decoded = try JSONDecoder().decode(SearchSuggestions.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.query, "Zaho")
        XCTAssertEqual(decoded.suggestions, ["Zaho", "Zaho - Iceberg"])
    }

    func testQueueEngineContextTitlePreservedAcrossAttachRadio() {
        var queue = QueueEngine()
        let seed = DemoCatalog.libraryTracks[0]
        queue.load(tracks: [seed], startAt: 0, contextTitle: "VERSATILE Mix")
        queue.attachRadio(sessionId: "rad-ctx", mode: .discover, upcomingTracks: DemoCatalog.discoveryTracks)
        XCTAssertEqual(queue.contextTitle, "VERSATILE Mix")
        XCTAssertEqual(queue.radioSessionId, "rad-ctx")
        XCTAssertTrue(queue.isRadioActive)
    }

    func testPlaybackSessionStoreRoundTripAndWindowing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceSessionTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PlaybackSessionStore(fileURL: dir.appendingPathComponent("session.json"))
        let tracks = (0..<200).map { idx in
            Track(id: "t-\(idx)", title: "Track \(idx)", artist: "Artist", durationSec: 180)
        }
        let snapshot = PlaybackSessionSnapshot(
            tracks: tracks,
            currentIndex: 120,
            currentTime: 42.5,
            duration: 180,
            contextTitle: "Late Night Mix",
            radioSessionId: "rad-120",
            radioMode: .discover,
            isRadioActive: true,
            isShuffled: true,
            repeatMode: .all,
            selectedMood: "Chill"
        )
        store.save(snapshot)

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.tracks.count, 150)
        XCTAssertEqual(loaded.tracks[loaded.currentIndex].id, "t-120")
        XCTAssertEqual(loaded.currentTime, 42.5)
        XCTAssertEqual(loaded.contextTitle, "Late Night Mix")
        XCTAssertEqual(loaded.radioSessionId, "rad-120")
        XCTAssertEqual(loaded.radioMode, .discover)
        XCTAssertTrue(loaded.isRadioActive)
        XCTAssertTrue(loaded.isShuffled)
        XCTAssertEqual(loaded.repeatMode, .all)
        XCTAssertEqual(loaded.selectedMood, "Chill")

        store.clear()
        XCTAssertNil(store.load())
    }

    func testContentCacheStoreRoundTripAccountIsolationAndClear() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceContentCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ContentCacheStore(fileURL: dir.appendingPathComponent("content-cache.json"))
        let accountA = UserAccount(serverURL: "https://music.example.com/", username: "Alice", password: "pw")
        let accountB = UserAccount(serverURL: "https://music.example.com", username: "bob", password: "pw")

        let snapshot = ContentCacheSnapshot(
            accountKey: ContentCacheStore.accountKey(for: accountA),
            capabilities: ServerCapabilities(
                service: "cadence",
                version: "0.1.5",
                discoveryEnabled: true,
                fullDiscoveryStreaming: true,
                saveToLibraryEnabled: true,
                lyricsEnabled: true,
                subsonicProxyEnabled: true
            ),
            homeFeedsByMood: [
                "All": DemoCatalog.homeFeed,
                "Chill": DemoCatalog.homeFeed(for: "Chill"),
            ],
            playlists: DemoCatalog.playlists,
            albums: DemoCatalog.albums,
            artists: DemoCatalog.artists,
            starredTracks: DemoCatalog.libraryTracks
        )
        store.save(snapshot)

        let loaded = try XCTUnwrap(store.load(for: accountA))
        XCTAssertEqual(loaded.capabilities.version, "0.1.5")
        XCTAssertEqual(loaded.homeFeedsByMood.count, 2)
        XCTAssertEqual(loaded.playlists.count, DemoCatalog.playlists.count)
        XCTAssertEqual(loaded.albums.count, DemoCatalog.albums.count)
        XCTAssertEqual(loaded.artists.count, DemoCatalog.artists.count)
        XCTAssertEqual(loaded.starredTracks.count, DemoCatalog.libraryTracks.count)

        // Different account must never read another account's cached library/home
        XCTAssertNil(store.load(for: accountB))

        store.clear()
        XCTAssertNil(store.load(for: accountA))
    }

    func testAudioRoutePolicyPausesOnBluetoothDisconnectEvenWithoutOldDeviceReason() {
        XCTAssertTrue(
            AudioRoutePolicy.shouldPause(
                reason: .oldDeviceUnavailable,
                previousOutputs: ["BluetoothA2DPOutput"],
                currentOutputs: ["Speaker"]
            )
        )
        XCTAssertTrue(
            AudioRoutePolicy.shouldPause(
                reason: .categoryChange,
                previousOutputs: ["BluetoothA2DPOutput"],
                currentOutputs: ["Speaker"]
            )
        )
        XCTAssertTrue(
            AudioRoutePolicy.shouldPause(
                reason: .noSuitableRouteForCategory,
                previousOutputs: ["BluetoothHFP"],
                currentOutputs: []
            )
        )
        XCTAssertFalse(
            AudioRoutePolicy.shouldPause(
                reason: .newDeviceAvailable,
                previousOutputs: ["Speaker"],
                currentOutputs: ["BluetoothA2DPOutput"]
            )
        )
        XCTAssertFalse(
            AudioRoutePolicy.shouldPause(
                reason: .override,
                previousOutputs: ["BluetoothA2DPOutput"],
                currentOutputs: ["Speaker"]
            )
        )
    }

    func testRadioBatchDecodesWithAndWithoutModeTracks() throws {
        let withModes = """
        {
          "session_id": "rad-modes",
          "mode": "balanced",
          "seed_label": "Personal Radio",
          "tracks": [],
          "mode_tracks": {
            "familiar": [],
            "balanced": [],
            "discover": []
          }
        }
        """
        let decodedFull = try JSONDecoder().decode(RadioBatch.self, from: Data(withModes.utf8))
        XCTAssertNotNil(decodedFull.tracks(for: .discover))
        XCTAssertEqual(decodedFull.tracks(for: .balanced)?.count, 0)

        let legacy = """
        {
          "session_id": "rad-legacy",
          "mode": "discover",
          "seed_label": "Legacy Radio",
          "tracks": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(RadioBatch.self, from: Data(legacy.utf8))
        XCTAssertNil(decodedLegacy.modeTracks)
        XCTAssertNil(decodedLegacy.tracks(for: .discover))
    }

    func testCrossfadeCurveEqualPowerAndBounds() {
        let start = CrossfadeCurve.gains(progress: 0.0)
        XCTAssertEqual(start.outgoing, 1.0, accuracy: 0.001)
        XCTAssertEqual(start.incoming, 0.0, accuracy: 0.001)

        let mid = CrossfadeCurve.gains(progress: 0.5)
        let powerSum = mid.outgoing * mid.outgoing + mid.incoming * mid.incoming
        XCTAssertEqual(powerSum, 1.0, accuracy: 0.001)

        let end = CrossfadeCurve.gains(progress: 1.0)
        XCTAssertEqual(end.outgoing, 0.0, accuracy: 0.001)
        XCTAssertEqual(end.incoming, 1.0, accuracy: 0.001)

        let clampedLow = CrossfadeCurve.gains(progress: -0.5)
        XCTAssertEqual(clampedLow.outgoing, 1.0, accuracy: 0.001)
        let clampedHigh = CrossfadeCurve.gains(progress: 2.0)
        XCTAssertEqual(clampedHigh.incoming, 1.0, accuracy: 0.001)
    }

    func testQueueEngineRemoveTrackAdjustsCurrentIndex() {
        let t1 = Track(id: "t1", title: "One", artist: "Artist", album: "Album", durationSec: 120)
        let t2 = Track(id: "t2", title: "Two", artist: "Artist", album: "Album", durationSec: 120)
        let t3 = Track(id: "t3", title: "Three", artist: "Artist", album: "Album", durationSec: 120)

        var engine = QueueEngine()
        engine.load(tracks: [t1, t2, t3], startAt: 2)
        XCTAssertEqual(engine.currentTrack?.id, "t3")

        // Removing a track before currentIndex shifts currentIndex down to keep pointing at t3.
        engine.removeTrack(id: "t1")
        XCTAssertEqual(engine.tracks.map(\.id), ["t2", "t3"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.currentTrack?.id, "t3")

        // Removing the current track keeps the clamped index valid.
        engine.removeTrack(id: "t3")
        XCTAssertEqual(engine.tracks.map(\.id), ["t2"])
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.currentTrack?.id, "t2")
    }

    func testQueueEngineShuffleAdvancesThroughUpNextAndRestoresOrder() {
        let tracks = (1...6).map { idx in
            Track(id: "s-\(idx)", title: "Song \(idx)", artist: "Artist", durationSec: 180)
        }
        var engine = QueueEngine()
        engine.load(tracks: tracks, startAt: 0)
        engine.toggleShuffle()
        XCTAssertTrue(engine.isShuffled)
        XCTAssertEqual(engine.currentTrack?.id, "s-1")

        let expectedUpNext = engine.upNextTracks.map(\.id)
        XCTAssertEqual(expectedUpNext.count, 5)
        for expectedId in expectedUpNext {
            let next = engine.advance()
            XCTAssertEqual(next?.id, expectedId)
        }
        XCTAssertNil(engine.advance())

        engine.repeatMode = .all
        let wrapped = engine.advance()
        XCTAssertNotNil(wrapped)

        engine.toggleShuffle()
        XCTAssertFalse(engine.isShuffled)
    }

    func testQueueEngineMoveUpcomingBoundsSafety() {
        var emptyEngine = QueueEngine()
        emptyEngine.moveUpcoming(from: IndexSet(integer: 0), to: 0)
        XCTAssertTrue(emptyEngine.tracks.isEmpty)

        var singleEngine = QueueEngine()
        singleEngine.load(tracks: [DemoCatalog.libraryTracks[0]], startAt: 0)
        singleEngine.moveUpcoming(from: IndexSet(integer: 0), to: 0)
        XCTAssertEqual(singleEngine.tracks.count, 1)

        var multiEngine = QueueEngine()
        multiEngine.load(tracks: DemoCatalog.libraryTracks, startAt: 0)
        multiEngine.moveUpcoming(from: IndexSet(integer: 99), to: 0)
        XCTAssertEqual(multiEngine.upNextTracks.count, 3)
    }

    func testDownloadExtensionResolutionNeverUsesView() {
        func resolve(url: String, suggested: String? = nil, type: String? = nil) -> String {
            AudioFileCheck.fileExtension(
                header: Data(), contentType: type, suggestedFilename: suggested, urlExtension: url
            )
        }
        XCTAssertEqual(resolve(url: "view", type: "audio/mpeg"), "mp3")
        XCTAssertEqual(resolve(url: "view", suggested: "track.flac"), "flac")
        XCTAssertEqual(resolve(url: "view"), "m4a")
        XCTAssertEqual(resolve(url: "", type: "audio/ogg"), "ogg")
    }

    func testURLNormalizationAndOpenSubsonicDirectBuildURL() throws {
        XCTAssertEqual(CadenceAPIClient.normalizedBaseURL(""), "")
        XCTAssertEqual(CadenceAPIClient.normalizedBaseURL("  / \n "), "")
        XCTAssertEqual(
            CadenceAPIClient.normalizedBaseURL("http://192.168.1.10:4533/"),
            "http://192.168.1.10:4533"
        )

        let subsonic = OpenSubsonicClient()
        let url = try subsonic.buildURL(
            serverURL: "navidrome.example.com/",
            endpoint: "ping.view",
            username: "alice",
            password: "secret"
        )
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "navidrome.example.com")
        XCTAssertEqual(url.path, "/rest/ping.view")

        XCTAssertThrowsError(
            try subsonic.buildURL(serverURL: "   ", endpoint: "ping.view", username: "alice", password: "secret")
        )
    }

    func testServerCapabilitiesDecodesLegacyAndV030Fields() throws {
        let legacyJSON = """
        {
          "service": "cadence",
          "version": "0.2.4",
          "discovery_enabled": true,
          "full_discovery_streaming": false,
          "save_to_library_enabled": false,
          "lyrics_enabled": true,
          "subsonic_proxy_enabled": true
        }
        """
        let legacy = try JSONDecoder().decode(ServerCapabilities.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.mode)
        XCTAssertNil(legacy.provider)
        XCTAssertNil(legacy.libraryDeleteEnabled)

        let v030JSON = """
        {
          "service": "cadence",
          "version": "0.3.0",
          "mode": "companion",
          "provider": "preview",
          "discovery_enabled": true,
          "full_discovery_streaming": false,
          "save_to_library_enabled": false,
          "library_delete_enabled": false,
          "lyrics_enabled": true,
          "subsonic_proxy_enabled": true
        }
        """
        let modern = try JSONDecoder().decode(ServerCapabilities.self, from: Data(v030JSON.utf8))
        XCTAssertEqual(modern.mode, "companion")
        XCTAssertEqual(modern.provider, "preview")
        XCTAssertEqual(modern.libraryDeleteEnabled, false)
    }

    func testOpenSubsonicSongParsingAndDirectStreamURL() throws {
        let subsonic = OpenSubsonicClient()
        let apiClient = CadenceAPIClient()
        let directAccount = UserAccount(serverURL: "https://navidrome.example.com", username: "alice", password: "pw")
        let row: [String: Any] = [
            "id": "song-42",
            "title": "Midnight Drive",
            "artist": "Chromatics",
            "album": "Night Drive",
            "albumId": "alb-7",
            "artistId": "art-3",
            "duration": 245,
            "coverArt": "cov-7",
            "starred": "2026-01-01T00:00:00Z",
        ]
        let track = try XCTUnwrap(subsonic.parseSong(row, account: directAccount))
        XCTAssertEqual(track.id, "song-42")
        XCTAssertEqual(track.albumId, "alb-7")
        XCTAssertEqual(track.artistId, "art-3")
        XCTAssertTrue(track.isStarred)
        XCTAssertTrue(track.inLibrary)
        XCTAssertTrue(track.artworkURL?.contains("/rest/getCoverArt.view") == true)

        let streamURL = try XCTUnwrap(apiClient.streamURL(account: directAccount, track: track, subsonic: subsonic))
        XCTAssertTrue(streamURL.absoluteString.contains("/rest/stream.view"))
        XCTAssertTrue(streamURL.absoluteString.contains("id=song-42"))
    }

    @MainActor
    func testTheDemoPlaysItsOwnMusic() async throws {
        let rig = Rig(account: DemoCatalog.demoAccount, network: .offline)
        let controller = rig.player
        defer { controller.setAccount(nil) }
        controller.play(tracks: DemoCatalog.libraryTracks, startAt: 0)
        XCTAssertEqual(controller.state, .loading)
        await controller.settle()

        let deck = rig.start(duration: 204)
        let file = try XCTUnwrap(deck.url)
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(try Data(contentsOf: file).prefix(4), Data("RIFF".utf8))
        XCTAssertTrue(controller.isPlaying)
        XCTAssertGreaterThan(rig.system.activations, 0, "Sound needs the audio session")
        rig.listen(to: 10)
        XCTAssertEqual(controller.currentTime, 10, "The clock moves")

        controller.togglePlayPause()
        XCTAssertFalse(controller.isPlaying)
        controller.togglePlayPause()
        XCTAssertTrue(controller.isPlaying)

        controller.setRepeatMode(.one)
        controller.next()
        await controller.settle()
        XCTAssertEqual(controller.queue.currentTrack?.id, "demo-lib-2")
        rig.start(duration: 180)
        XCTAssertTrue(controller.isPlaying)
        XCTAssertNotEqual(rig.decks.live.url, file)
    }

    @MainActor
    func testADemoSongSkippedWhileItIsWrittenDoesNotStart() async {
        let rig = Rig(account: DemoCatalog.demoAccount)
        defer { rig.player.setAccount(nil) }
        rig.player.play(tracks: DemoCatalog.libraryTracks, startAt: 0)
        rig.player.next()
        rig.player.pause()
        await rig.player.settle()

        XCTAssertEqual(rig.player.queue.currentTrack?.id, "demo-lib-2")
        XCTAssertEqual(rig.decks.live.url?.lastPathComponent, "demo-lib-2.wav")
        rig.decks.live.ready(duration: 180)
        XCTAssertFalse(rig.decks.live.isPlaying)
    }

    func testDemoTunesLastAsLongAsTheirSongAndDiffer() {
        let first = DemoTune.wav(id: "demo-lib-1", seconds: 60)
        XCTAssertEqual(first.count, 44 + 60 * DemoTune.rate * 2)
        XCTAssertEqual(first, DemoTune.wav(id: "demo-lib-1", seconds: 60))
        XCTAssertNotEqual(first, DemoTune.wav(id: "demo-lib-2", seconds: 60))

        let samples = first.dropFirst(44).withUnsafeBytes { bytes in
            (0..<(bytes.count / 2)).map { Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) }
        }
        let peak = samples.map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 9_000, "Loud enough to hear")
        XCTAssertLessThan(peak, 32_000, "Never clipped")
        XCTAssertLessThan(abs(samples.last ?? 0), 50, "Fades out")
    }

    func testHomeFeedAndSearchHomeBackwardAndV040Decoding() throws {
        let legacyHomeJSON = """
        {
          "mood": "All",
          "moods": ["All", "Chill"],
          "speed_dial": [
            {"id": "sd-1", "kind": "album", "title": "Dima", "subtitle": "Zaho", "target_id": "alb-1", "tracks": []}
          ],
          "quick_picks": [
            {"id": "t-1", "title": "Iceberg", "artist": "Zaho"}
          ],
          "made_for_you": [
            {"id": "supermix", "title": "My Supermix", "subtitle": "Mix", "accent_hex": "#FF3B5C", "track_count": 20}
          ],
          "listen_again": [],
          "recommended_artists": [],
          "new_in_library": []
        }
        """
        let legacy = try JSONDecoder().decode(HomeFeed.self, from: Data(legacyHomeJSON.utf8))
        XCTAssertEqual(legacy.speedDial.count, 1)
        XCTAssertTrue(legacy.worthSaving.isEmpty)
        XCTAssertNil(legacy.listeningPulse)
        XCTAssertEqual(legacy.madeForYou.first?.kind, "editorial")

        let encoded = try JSONEncoder().encode(DemoCatalog.homeFeed)
        let decoded = try JSONDecoder().decode(HomeFeed.self, from: encoded)
        XCTAssertGreaterThanOrEqual(decoded.speedDial.count, 10)
        XCTAssertFalse(decoded.worthSaving.isEmpty)
        XCTAssertEqual(decoded.listeningPulse?.timeBucket, "evening")

        let searchData = try JSONEncoder().encode(DemoCatalog.searchHome)
        let decodedSearch = try JSONDecoder().decode(SearchHome.self, from: searchData)
        XCTAssertFalse(decodedSearch.vibeTiles.isEmpty)
        XCTAssertFalse(decodedSearch.suggestedQueries.isEmpty)
    }

    func testMixDetailBackwardAndV041Decoding() throws {
        let legacyMixJSON = """
        {
          "mix": {
            "id": "supermix",
            "title": "My Supermix",
            "subtitle": "Mix",
            "accent_hex": "#FF3B5C",
            "track_count": 10
          },
          "tracks": []
        }
        """
        let legacy = try JSONDecoder().decode(MixDetail.self, from: Data(legacyMixJSON.utf8))
        XCTAssertEqual(legacy.mix.id, "supermix")
        XCTAssertNil(legacy.mode)
        XCTAssertNil(legacy.style)
        XCTAssertNil(legacy.libraryRatio)

        let v041JSON = """
        {
          "mix": {
            "id": "supermix",
            "title": "My Supermix",
            "subtitle": "Mix",
            "accent_hex": "#FF3B5C",
            "track_count": 20
          },
          "tracks": [],
          "mode": "familiar",
          "style": "deep_cuts",
          "library_ratio": 0.78,
          "insights_note": "Deep cuts · 78% Library / 22% Discovery",
          "generated_at": 1765616894
        }
        """
        let decoded = try JSONDecoder().decode(MixDetail.self, from: Data(v041JSON.utf8))
        XCTAssertEqual(decoded.mode, .familiar)
        XCTAssertEqual(decoded.style, .deepCuts)
        XCTAssertEqual(decoded.libraryRatio, 0.78)
        XCTAssertEqual(decoded.insightsNote, "Deep cuts · 78% Library / 22% Discovery")
        XCTAssertEqual(decoded.generatedAt, 1765616894)
    }
}
