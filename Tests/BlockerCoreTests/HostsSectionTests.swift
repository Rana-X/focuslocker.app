import BlockerCore
import XCTest

final class HostsSectionTests: XCTestCase {
    private let stockHosts = """
    ##
    # Host Database
    #
    # localhost is used to configure the loopback interface
    # when the system is booting.  Do not change this entry.
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost
    10.0.0.5 my-nas.lan

    """

    func testAddsSectionWithVariantsAndIPv6() {
        let output = HostsSection.render(existing: stockHosts, domains: ["youtube.com", "m.youtube.com"])
        XCTAssertTrue(output.hasPrefix(stockHosts))
        XCTAssertTrue(output.contains(HostsSection.beginMarker))
        XCTAssertTrue(output.contains(HostsSection.endMarker))
        for host in ["youtube.com", "www.youtube.com", "m.youtube.com"] {
            XCTAssertTrue(output.contains("0.0.0.0 \(host)\n"), host)
            XCTAssertTrue(output.contains(":: \(host)\n"), host)
        }
        // m.youtube.com is listed once even though it is also a variant of youtube.com.
        XCTAssertEqual(output.components(separatedBy: "0.0.0.0 m.youtube.com\n").count, 2)
        XCTAssertFalse(output.contains("www.m.youtube.com"))
    }

    func testIdempotent() {
        let once = HostsSection.render(existing: stockHosts, domains: DefaultBlocklist.domains)
        let twice = HostsSection.render(existing: once, domains: DefaultBlocklist.domains)
        XCTAssertEqual(once, twice)
    }

    func testRemovingRestoresOriginalExactly() {
        let blocked = HostsSection.render(existing: stockHosts, domains: ["youtube.com"])
        XCTAssertEqual(HostsSection.render(existing: blocked, domains: []), stockHosts)
        XCTAssertEqual(HostsSection.removingSection(from: blocked), stockHosts)
    }

    func testUpdatingListReplacesOnlyTheSection() {
        let first = HostsSection.render(existing: stockHosts, domains: ["youtube.com"])
        let userAddedAfter = first + "192.168.1.9 printer.lan\n"
        let second = HostsSection.render(existing: userAddedAfter, domains: ["reddit.com"])
        XCTAssertFalse(second.contains("youtube.com"))
        XCTAssertTrue(second.contains("0.0.0.0 reddit.com"))
        XCTAssertTrue(second.contains("192.168.1.9 printer.lan\n"))
        XCTAssertTrue(second.contains("10.0.0.5 my-nas.lan\n"))
        XCTAssertEqual(second.components(separatedBy: HostsSection.beginMarker).count, 2)
    }

    func testRepairsBlockWithMissingEndMarker() {
        let damaged = stockHosts + "\n" + HostsSection.beginMarker + "\n0.0.0.0 youtube.com\n:: youtube.com\n# my note\n"
        let repaired = HostsSection.render(existing: damaged, domains: ["youtube.com"])
        XCTAssertTrue(repaired.contains("# my note\n"), "user lines after a damaged block survive")
        XCTAssertEqual(repaired.components(separatedBy: HostsSection.beginMarker).count, 2)
        XCTAssertEqual(HostsSection.render(existing: repaired, domains: ["youtube.com"]), repaired)
    }

    func testRemovesStrayEndMarker() {
        let stray = stockHosts + HostsSection.endMarker + "\n"
        XCTAssertEqual(HostsSection.render(existing: stray, domains: []), stockHosts)
    }

    func testFileWithoutTrailingNewline() {
        let noNewline = "127.0.0.1 localhost"
        let output = HostsSection.render(existing: noNewline, domains: ["youtube.com"])
        XCTAssertTrue(output.hasPrefix("127.0.0.1 localhost\n"))
        XCTAssertEqual(HostsSection.render(existing: output, domains: ["youtube.com"]), output)
    }

    func testEmptyFile() {
        let output = HostsSection.render(existing: "", domains: ["youtube.com"])
        XCTAssertTrue(output.hasPrefix(HostsSection.beginMarker))
        XCTAssertEqual(HostsSection.render(existing: output, domains: []), "")
    }
}
