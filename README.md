# SwiftFolderIndex

A Swift package for macOS 14 and later. It lists relative paths and sizes or extracts ATX headings with line numbers from UTF-8 Markdown. Entries are ordered by the UTF-8 bytes of each relative path. No dependencies.

## Install

No version is tagged yet, so depend on the branch (or pin a commit with `revision:`):

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/chernistry/SwiftFolderIndex.git", branch: "main")
],
targets: [
    .target(name: "MyTarget", dependencies: [
        .product(name: "SwiftFolderIndex", package: "SwiftFolderIndex")
    ])
]
```

## Use

```swift
import Foundation
import SwiftFolderIndex

func headings(in folder: URL) throws -> [String] {
    let options = try FolderIndex.Options(root: folder, kind: .outline)
    let index = try FolderIndex.collect(options) { try Task.checkCancellation() }
    return index.entries.flatMap { $0.headings.map { $0.text } }
}
```

Use `.inventory` for file metadata and `filter:` for a case-insensitive filename substring. There are no wildcards, and canonically equivalent Unicode spellings match. Run scans off the main thread. Cancellation is cooperative. The default initializer resolves the selected root once. Scans skip descendant symlinks, hidden items, directories ending in `.app` and directories with these names, ignoring case: `node_modules`, `vendor`, `build`, `DerivedData`, `dist`, `target`, `Pods`, `Carthage`, `coverage`, `__pycache__`, `venv`. This applies even if such a directory holds your own files.

The Markdown parser handles ATX headings only. It skips fenced code, including fences opened on a list-marker line. It is not a full CommonMark parser: a `#` line inside an HTML comment, an HTML block or YAML front matter is reported as a heading.

## Limits

Each scan permits up to 50,000 visited entries, 2,000 matches, 64 nested levels, 10,000 headings and 1 MiB of paths and heading text. An outline reads at most 4 MiB per file and 32 MiB total. Exceeding a limit throws an error. A limit error discards the whole scan. So does one unreadable subdirectory or matching file (`.inventory` also needs read permission on every matching file). The root `/` is refused.

Change detection is best effort. A file deleted, replaced or resized between listing and reading makes the scan throw and return nothing; other concurrent edits may go unnoticed.

## Test

Run `swift test` on a Mac with Swift 6. The tests create disposable folders from scratch. They cover links, filtering, Unicode names, heading syntax, the 4 MiB per-file, 10,000-heading and 2,000-match limits, and stopping from `checkStop`. They do not cover `Task` cancellation or the 32 MiB, 1 MiB, 50,000-entry and 64-level limits.

## License

Apache License 2.0. See [LICENSE](LICENSE).
