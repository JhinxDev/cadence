import XCTest
@testable import CadenceCore

@MainActor
final class PageCacheTests: XCTestCase {
    func testAPageIsFreshForAWhileAndKeptAfterwards() {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let pages = PageCache(now: { now })
        pages.store(["a"], for: "album:1")

        now += 299
        XCTAssertEqual(pages.entry("album:1", as: [String].self)?.isFresh, true)
        now += 2
        XCTAssertEqual(pages.entry("album:1", as: [String].self)?.isFresh, false)
        XCTAssertEqual(pages.entry("album:1", as: [String].self)?.value, ["a"])
        XCTAssertEqual(pages.entry("album:1", as: [String].self, maxAge: 600)?.isFresh, true)
        XCTAssertNil(pages.entry("album:1", as: Int.self))
        XCTAssertNil(pages.entry("album:2", as: [String].self))
    }

    func testThePageUsedLongestAgoGoesFirst() {
        let pages = PageCache(limit: 2)
        pages.store(1, for: "one")
        pages.store(2, for: "two")
        _ = pages.entry("one", as: Int.self)
        pages.store(3, for: "three")

        XCTAssertNotNil(pages.entry("one", as: Int.self))
        XCTAssertNil(pages.entry("two", as: Int.self))
        XCTAssertNotNil(pages.entry("three", as: Int.self))

        pages.remove("one")
        XCTAssertNil(pages.entry("one", as: Int.self))
        pages.removeAll()
        XCTAssertNil(pages.entry("three", as: Int.self))
    }

    func testPagesAreForgottenWithTheAccount() {
        let services = CadenceServices(
            transport: FakeTransport(),
            accounts: MemoryAccountStore(),
            downloadTransport: FakeDownloadTransport(),
            network: NetworkStatusCenter(),
            storageRoot: Samples.directory(),
            deviceName: "Test iPhone",
            defaults: UserDefaults(suiteName: "cadence-pages-\(UUID().uuidString)")!
        )
        services.signIn(account: Samples.account, capabilities: ServerCapabilities())
        services.pages.store(1, for: "page")

        services.signIn(account: Samples.account, capabilities: ServerCapabilities())
        XCTAssertNotNil(services.pages.entry("page", as: Int.self), "the same account keeps them")

        services.signIn(account: Samples.navidrome, capabilities: ServerCapabilities())
        XCTAssertNil(services.pages.entry("page", as: Int.self))

        services.pages.store(1, for: "page")
        services.signOut()
        XCTAssertNil(services.pages.entry("page", as: Int.self))
    }

    private func smaller(_ address: String, _ pixels: Int) -> String? {
        ArtworkSize.smaller(URL(string: address)!, pixels: pixels)?.absoluteString
    }

    func testCatalogCoversAreAskedForAtTheSizeShown() {
        let deezer = "https://cdn-images.dzcdn.net/images/cover/abc123/1000x1000-000000-80-0-0.jpg"
        func at(_ side: Int) -> String {
            "https://cdn-images.dzcdn.net/images/cover/abc123/\(side)x\(side)-000000-80-0-0.jpg"
        }
        XCTAssertEqual(smaller(deezer, 144), at(144))
        XCTAssertEqual(smaller(deezer, 100), at(144))
        XCTAssertEqual(smaller(deezer, 145), at(264))
        XCTAssertEqual(smaller(deezer, 500), at(500))
        XCTAssertNil(smaller(deezer, 600), "1000 is what it is")
        XCTAssertNil(smaller(at(144), 500), "never larger")

        let google = "https://lh3.googleusercontent.com/AbC-d_1"
        XCTAssertEqual(smaller(google + "=w544-h544-l90-rj", 144), google + "=w144-h144-l90-rj")
        XCTAssertEqual(smaller(google + "=s544", 264), google + "=s264")
        XCTAssertEqual(smaller(google + "=w544-h272-l90-rj", 264), google + "=w264-h132-l90-rj")
        XCTAssertNil(smaller(google + "=s144", 144))
        XCTAssertNil(smaller(google, 144))
    }

    func testLibraryCoversAreSmallerTooAndOtherAddressesAreLeftAlone() {
        XCTAssertEqual(smaller("/api/v1/artwork/al-1?size=600", 144), "/api/v1/artwork/al-1?size=144")
        XCTAssertEqual(
            smaller("https://m.example.com/rest/getCoverArt.view?u=a&size=600&id=1", 264),
            "https://m.example.com/rest/getCoverArt.view?u=a&size=264&id=1"
        )
        XCTAssertNil(smaller("/api/v1/artwork/al-1?size=100", 144))
        XCTAssertNil(smaller("https://example.com/cover.jpg?size=600", 144))
        XCTAssertNil(smaller("file:///covers/1000x1000-a.art", 144))
    }
}
