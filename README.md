# SwiftFolderIndex

A Swift package for macOS 14 and later. It lists relative paths and sizes or extracts ATX headings with line numbers from UTF-8 Markdown. Entries are ordered by the UTF-8 bytes of each relative path. No dependencies.

```swift
import Foundation
import SwiftFolderIndex

func headings(in folder: URL) throws -> [String] {
    let options = try FolderIndex.Options(root: folder, kind: .outline)
    let index = try FolderIndex.collect(options) { try Task.checkCancellation() }
    return index.entries.flatMap { $0.headings.map { $0.text } }
}
```

Use `.inventory` for file metadata and `filter:` for a literal case-insensitive filename substring. Run scans off the main thread. Cancellation is cooperative. The default initializer resolves the selected root once. Scans skip descendant symlinks, hidden items, app bundles and common generated directories. The Markdown parser skips fenced examples and handles ATX headings only.

## Limits

Each scan permits up to 50,000 visited entries, 2,000 matches, 64 nested levels, 10,000 headings and 1 MiB of paths and heading text. An outline reads at most 4 MiB per file and 32 MiB total. Exceeding a limit throws an error. Change detection is best effort. Concurrent edits can affect a scan.

## Test

Run `swift test` on a Mac with Swift 6. The tests create disposable folders from scratch. They cover links, filtering, Unicode, heading syntax, size limits and cancellation.
