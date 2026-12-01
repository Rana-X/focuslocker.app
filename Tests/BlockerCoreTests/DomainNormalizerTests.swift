import BlockerCore
import XCTest

final class DomainNormalizerTests: XCTestCase {
    func testStripsSchemePathQueryPortAndWWW() throws {
        XCTAssertEqual(try DomainNormalizer.normalize("https://WWW.YouTube.com/watch?v=abc#t=1"), "youtube.com")
        XCTAssertEqual(try DomainNormalizer.normalize("http://m.youtube.com:443/feed"), "m.youtube.com")
        XCTAssertEqual(try DomainNormalizer.normalize("  Reddit.COM  "), "reddit.com")
        XCTAssertEqual(try DomainNormalizer.normalize("//youtu.be/xyz"), "youtu.be")
        XCTAssertEqual(try DomainNormalizer.normalize("*.googlevideo.com"), "googlevideo.com")
        XCTAssertEqual(try DomainNormalizer.normalize("youtube.com."), "youtube.com")
        XCTAssertEqual(try DomainNormalizer.normalize("user:pw@x.com/path"), "x.com")
    }

    func testRejectsJunk() {
        let junk = ["", "   ", "youtube", "not a site", "http://", "127.0.0.1", "exa_mple.com",
                    "-bad.com", "bad-.com", "a..com", "localhost", "foo.123", "x.com:abc", "apple.com"]
        for input in junk {
            XCTAssertThrowsError(try DomainNormalizer.normalize(input), "should reject \(input)")
        }
    }

    func testNormalizeListDeduplicatesAndReportsRejected() {
        let (valid, rejected) = DomainNormalizer.normalizeList(["YouTube.com", "https://youtube.com/x", "nope", "ytimg.com"])
        XCTAssertEqual(valid, ["youtube.com", "ytimg.com"])
        XCTAssertEqual(rejected, ["nope"])
    }

    func testDefaultListIsAllValid() {
        let (valid, rejected) = DomainNormalizer.normalizeList(DefaultBlocklist.domains)
        XCTAssertEqual(valid, DefaultBlocklist.domains)
        XCTAssertTrue(rejected.isEmpty)
    }
}
