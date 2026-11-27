import Foundation
import PathKit

/// Content-addressed store of previously generated file contents, kept at
/// `.genesis/objects/ab/cdef…` and keyed by the same SHA-256 the manifest
/// records for each file. The manifest is the index: the base for a 3-way
/// merge of `path` is simply the object named by that path's manifest hash.
///
/// Only text files up to `maxObjectSize` are stored, since those are the only
/// ones a line merge can use. Objects no manifest or conflict report refers
/// to are pruned after every write.
struct ObjectStore {
    static let maxObjectSize = 1024 * 1024

    let root: Path

    init(destination: Path) {
        root = destination + ".genesis/objects"
    }

    func path(for hash: String) -> Path {
        let prefix = String(hash.prefix(2))
        let rest = String(hash.dropFirst(2))
        return root + prefix + rest
    }

    func read(_ hash: String) -> Data? {
        let path = self.path(for: hash)
        guard path.isFile else { return nil }
        return try? path.read()
    }

    /// Whether `data` is worth storing — small enough, and text rather than
    /// binary (valid UTF-8 with no NUL bytes).
    static func isStorable(_ data: Data) -> Bool {
        guard data.count <= maxObjectSize else { return false }
        if data.contains(0) { return false }
        return String(data: data, encoding: .utf8) != nil
    }

    func write(_ data: Data, hash: String) throws {
        let path = self.path(for: hash)
        if path.exists { return }
        try path.parent().mkpath()
        try path.write(data)
    }

    /// Deletes every object whose hash isn't in `keeping`, then removes empty
    /// prefix directories.
    func prune(keeping: Set<String>) throws {
        guard root.isDirectory else { return }
        for prefixDir in try root.children() where prefixDir.isDirectory {
            for object in try prefixDir.children() {
                let hash = prefixDir.lastComponent + object.lastComponent
                if !keeping.contains(hash) {
                    try object.delete()
                }
            }
            if try prefixDir.children().isEmpty {
                try prefixDir.delete()
            }
        }
    }
}
