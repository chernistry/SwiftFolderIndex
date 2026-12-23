import Foundation
import XCTest
import SwiftFolderIndex

final class ScanTests: XCTestCase {
    private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var root: URL { temp.appendingPathComponent("project") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: temp)
    }

    private func write(_ path: String, _ contents: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func request(_ kind: FolderIndex.Mode = .inventory, _ filter: String = "") throws -> FolderIndex.Options {
        try FolderIndex.Options(root: root, kind: kind, filter: filter)
    }

    func testInventoryIsOrderedAndSkipsHiddenFilesPackagesDependenciesAndLinks() throws {
        try write("z/file.txt", "é")
        try write("A.md", "# Intro")
        for folder in [".hidden", ".git", "Test.APP", "node_modules", "vendor", "build", "DerivedData"] {
            try write("\(folder)/hidden.md", "private")
        }
        try write(".env", "private")
        let outside = temp.appendingPathComponent("outside.md")
        try Data("# Outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.md"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: temp)
        let input = try request()
        let scan = try FolderIndex.collect(input) {}
        XCTAssertEqual(scan.entries.map(\.path), ["A.md", "z/file.txt"])
        XCTAssertEqual(scan.entries.map(\.size), [7, 2])
        XCTAssertTrue(scan.entries.allSatisfy { $0.headings.isEmpty })
        XCTAssertEqual(try FolderIndex.collect(input) {}, scan)
        XCTAssertEqual(try JSONDecoder().decode(FolderIndex.self, from: JSONEncoder().encode(scan)), scan)
    }

    func testFilterIsLiteralCaseInsensitiveAndOnlyMatchesBasename() throws {
        try write("note[1]/other.txt", "")
        try write("folder/myNote[1].txt", "content")
        try write("note1.txt", "")
        let scan = try FolderIndex.collect(request(.inventory, "NOTE[1]")) {}
        XCTAssertEqual(scan.entries.map(\.path), ["folder/myNote[1].txt"])
        let input = try request(.inventory, "*.txt")
        let empty = try FolderIndex.collect(input) {}
        XCTAssertTrue(empty.entries.isEmpty)
    }

    func testOutlineTracksLineNumbersAndRequiresMatchingFenceClosers() throws {
        let lines = [
            "\u{FEFF}# Intro", "", "   ## Swift ###", "    # indented", "####### too many",
            "~~~swift", "# code", "```", "### still code", "~~~~", "### C#",
            "````", "```", "# short closer", "```` trailing", "# still fenced", "````",
            "#no space", "######\tEnd", "#"
        ]
        try write("ReadMe.MD", lines.joined(separator: "\r\n"))
        try write("blank.markdown", "plain text")
        try write("ignore.txt", "# Ignore")
        let input = try request(.outline)
        let scan = try FolderIndex.collect(input) {}
        XCTAssertEqual(scan.entries.map(\.path), ["ReadMe.MD", "blank.markdown"])
        let first = try XCTUnwrap(scan.entries.first)
        XCTAssertEqual(first.headings.map(\.text), ["Intro", "Swift", "C#", "End", ""])
        XCTAssertEqual(first.headings.map(\.line), [1, 3, 11, 19, 20])
        XCTAssertEqual(first.headings.map(\.level), [1, 2, 3, 6, 1])
    }

    func testOutlineFailsOnInvalidUTF8OrExcessiveInput() throws {
        try Data([255]).write(to: root.appendingPathComponent("bad.md"))
        try Data(repeating: 32, count: 4 * 1024 * 1024 + 1).write(to: root.appendingPathComponent("big.md"))
        try write("many.md", String(repeating: "# heading\n", count: 10_001))
        for (name, reason) in [("bad", "UTF-8"), ("big", "4 MiB"), ("many", "10,000")] {
            XCTAssertThrowsError(try FolderIndex.collect(request(.outline, name)) {}) {
                XCTAssertTrue($0.localizedDescription.contains(reason), $0.localizedDescription)
            }
        }
        XCTAssertEqual(try FolderIndex.collect(request()) {}.entries.count, 3)
    }

    func testReplacingRootDirectoryWithSymlinkFails() throws {
        let input = try request()
        let replacement = temp.appendingPathComponent("replacement")
        try FileManager.default.moveItem(at: root, to: replacement)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: replacement)
        XCTAssertThrowsError(try FolderIndex.collect(input) {})
    }

    func testInventoryFailsInsteadOfTruncatingAtFileLimit() throws {
        for i in 0...2_000 {
            try Data().write(to: root.appendingPathComponent("item-\(i)"))
        }
        XCTAssertThrowsError(try FolderIndex.collect(request()) {}) {
            XCTAssertTrue($0.localizedDescription.contains("2,000"))
        }
    }

    func testStopIsCheckedDuringScanning() throws {
        enum Stop: Error { case requested }
        try write("readme.md", String(repeating: "line\n", count: 2_000))
        var checks = 0
        XCTAssertThrowsError(try FolderIndex.collect(request(.outline)) {
            checks += 1
            if checks == 10 { throw Stop.requested }
        }) {
            XCTAssertTrue($0 is Stop)
        }
        XCTAssertEqual(checks, 10)
    }

    func testUnicodeAndAnUnterminatedLastLine() throws {
        try write("会議/é.md", "# Hello\nplain\n## World")
        let index = try FolderIndex.collect(request(.outline))
        XCTAssertEqual(index.entries.first?.headings.map(\.line), [1, 3])
        XCTAssertEqual(index.entries.first?.headings.map(\.text), ["Hello", "World"])
    }

    func testRefusesRootAndRemoteURLs() throws {
        XCTAssertThrowsError(try FolderIndex.collect(.init(root: URL(fileURLWithPath: "/"))))
        let remote = try XCTUnwrap(URL(string: "https://example.org/folder"))
        XCTAssertThrowsError(try FolderIndex.Options(root: remote))
        XCTAssertThrowsError(try FolderIndex.collect(.init(canonicalRoot: remote)))
    }
}
