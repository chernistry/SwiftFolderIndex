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

    func testFencesOpenedAfterListAndQuoteMarkersKeepEveryRealHeading() throws {
        let cases: [(name: String, lines: [String], headings: [String])] = [
            ("bullet", ["- ```sh", "  # code", "  ```", "", "# Real"], ["Real"]),
            ("star-tilde", ["* ~~~", "  # code", "  ~~~", "# Real"], ["Real"]),
            ("ordered", ["1. ```", "   # code", "   ```", "# Real"], ["Real"]),
            ("ordered-wide", ["10) ```", "    # code", "", "    ```", "# Real"], ["Real"]),
            ("nested", ["- - ```", "    # code", "    ```", "# Real"], ["Real"]),
            ("nested-indented", ["- a", "  + ```", "    # code", "    ```", "# Real"], ["Real"]),
            ("quote", ["> ```", "> # code", "> ```", "# Real"], ["Real"]),
            ("quote-in-list", ["- > ```", "  > # code", "  > ```", "# Real"], ["Real"]),
            ("tab", ["-\t```", "\t# code", "\t```", "# Real"], ["Real"]),
            ("content-is-not-a-closer", ["- ```", "  - ```", "  # code", "  ```", "# Real"], ["Real"]),
            ("open-in-quote", ["> ```", "> # code", "# Real"], ["Real"]),
            ("open-in-list", ["- ```", "  # code", "# Real"], ["Real"]),
            ("open-at-top", ["```", "# code", "- ```", "# code"], []),
            ("after-ended-item", ["- ```", "```", "# code", "```", "# Real"], ["Real"]),
            ("inline-code", ["- `a` item", "- ```b``` item", "1. run `c`", "> `d`", "- - -", "# Real"], ["Real"]),
            ("indented-code", ["-     ```", ">     ```", "# Real"], ["Real"]),
            ("indented-closer", ["- ```", "  # code", "     ```", "  # Real"], ["Real"]),
            ("tab-content", ["- ```", "\t# code", "  # code", "  ```", "# Real"], ["Real"]),
            ("heading-after-marker", ["- # item", "1. # item", "# Real"], ["Real"])
        ]
        for item in cases {
            try write("\(item.name).md", item.lines.joined(separator: "\n"))
        }
        let index = try FolderIndex.collect(request(.outline)) {}
        XCTAssertEqual(index.entries.count, cases.count)
        for item in cases {
            let entry = index.entries.first { $0.path == "\(item.name).md" }
            XCTAssertEqual(entry?.headings.map(\.text), item.headings, item.name)
        }
    }

    func testFilterMatchesCanonicallyEquivalentNames() throws {
        let composed = "\u{E9}", decomposed = "e\u{301}"
        // POSIX keeps the exact bytes; Foundation URLs would decompose both names.
        for name in ["nfc-\(composed).txt", "nfd-\(decomposed).txt"] {
            let fd = open(root.path + "/" + name, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            XCTAssertGreaterThanOrEqual(fd, 0)
            close(fd)
        }
        let stored = try FolderIndex.collect(request()) {}.entries.map { Array($0.path.utf8) }
        XCTAssertEqual(stored, [Array("nfc-\(composed).txt".utf8), Array("nfd-\(decomposed).txt".utf8)])
        for filter in [composed, decomposed, "\u{C9}"] {
            let index = try FolderIndex.collect(request(.inventory, filter)) {}
            XCTAssertEqual(index.entries.count, 2, "filter bytes \(Array(filter.utf8))")
        }
        // A base letter alone treats both forms alike.
        XCTAssertTrue(try FolderIndex.collect(request(.inventory, "-e")) {}.entries.isEmpty)
    }

    func testRefusesRootAndRemoteURLs() throws {
        XCTAssertThrowsError(try FolderIndex.collect(.init(root: URL(fileURLWithPath: "/"))))
        let remote = try XCTUnwrap(URL(string: "https://example.org/folder"))
        XCTAssertThrowsError(try FolderIndex.Options(root: remote))
        XCTAssertThrowsError(try FolderIndex.collect(.init(canonicalRoot: remote)))
    }
}
