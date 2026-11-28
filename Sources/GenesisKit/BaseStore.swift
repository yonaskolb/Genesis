import Foundation
import PathKit

/// A readable mirror of the last template output applied to each tracked
/// file, at `.genesis/base/{template}/<path>`. It is the base for 3-way
/// merges, and since it's checked in, PR diffs of it show exactly how the
/// template's output changed.
///
/// The manifest stays the source of truth: a mirror file is only used as a
/// base when its hash matches the manifest entry, so a hand-edited or stale
/// mirror falls back to a whole-file conflict instead of a wrong merge.
///
/// Only text files up to `maxSize` are mirrored, since those are the only
/// ones a line merge can use.
struct BaseStore {
    static let maxSize = 1024 * 1024

    let root: Path

    init(destination: Path, templateName: String) {
        root = destination + ".genesis/base" + templateName
    }

    func path(for relPath: String) -> Path {
        return root + relPath
    }

    /// The base for `relPath`, if the mirror holds exactly the content the
    /// manifest recorded.
    func read(_ relPath: String, hash: String) -> Data? {
        let path = self.path(for: relPath)
        guard path.isFile, let data: Data = try? path.read(), Hasher.sha256(data) == hash else { return nil }
        return data
    }

    /// Whether `data` is worth mirroring — small enough, and text rather than
    /// binary (valid UTF-8 with no NUL bytes).
    static func isStorable(_ data: Data) -> Bool {
        guard data.count <= maxSize else { return false }
        if data.contains(0) { return false }
        return String(data: data, encoding: .utf8) != nil
    }

    /// Makes the mirror match `entries`: writes content that changed (taken
    /// from `contents`, keyed by hash), leaves files already at the right
    /// hash alone, and deletes mirror files for paths no longer tracked or
    /// without text content.
    func sync(entries: [Manifest.FileEntry], contents: [String: Data]) throws {
        var expected: Set<String> = []
        for entry in entries {
            let path = self.path(for: entry.path)
            if read(entry.path, hash: entry.hash) != nil {
                expected.insert(entry.path)
                continue
            }
            if let data = contents[entry.hash] {
                try path.parent().mkpath()
                try path.write(data)
                expected.insert(entry.path)
            } else if path.exists {
                try path.delete()
            }
        }

        guard root.isDirectory else { return }
        for file in try root.recursiveChildren() where file.isFile {
            let relPath = String(file.string.dropFirst(root.string.count + 1))
            if !expected.contains(relPath) {
                try file.delete()
            }
        }
        try deleteEmptyDirectories(in: root)
    }
}

/// Deletes empty directories under (and including) `directory`, deepest first.
func deleteEmptyDirectories(in directory: Path) throws {
    guard directory.isDirectory else { return }
    for child in try directory.children() where child.isDirectory {
        try deleteEmptyDirectories(in: child)
    }
    if try directory.children().isEmpty {
        try directory.delete()
    }
}

enum GenesisDirectory {
    static func path(in destination: Path) -> Path {
        return destination + ".genesis"
    }

    /// Ignores the conflict report and its copies, which only exist until the
    /// conflicts are resolved. Written whenever `.genesis/` is, unless a
    /// `.gitignore` is already there (it may have been customised).
    static func writeGitignore(in destination: Path) throws {
        let path = self.path(in: destination) + ".gitignore"
        let contents = "# Written by Genesis. Conflict reports are temporary, so don't commit them.\nconflicts/\n"
        if path.exists { return }
        try path.parent().mkpath()
        try path.write(contents)
    }

    /// Removes `.genesis/` subdirectories left empty, and `.genesis/` itself
    /// when nothing but its `.gitignore` is left (an untracked generation
    /// leaves nothing behind once its conflicts are resolved).
    static func cleanUp(in destination: Path) throws {
        let root = path(in: destination)
        guard root.isDirectory else { return }
        for child in try root.children() where child.isDirectory {
            try deleteEmptyDirectories(in: child)
        }
        let remaining = try root.children().filter { $0.lastComponent != ".gitignore" }
        if remaining.isEmpty {
            try root.delete()
        }
    }
}
