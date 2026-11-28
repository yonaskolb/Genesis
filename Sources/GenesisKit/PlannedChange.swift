import Foundation
import PathKit

/// One file's outcome in a regeneration that hasn't been written yet, from
/// `GenerationResult.plan(...)`. Used by `genesis diff`.
public struct PlannedChange {
    public let path: Path
    /// What `writeFiles` would report for this file.
    public let state: FileResult.State
    /// For renames: the path the file moves from.
    public let previousPath: Path?
    /// The file on disk now, or nil if it doesn't exist.
    public let current: Data?
    /// For renames: the file on disk at `previousPath` now.
    public let previousCurrent: Data?
    /// What would be on disk afterwards, or nil if the file would be deleted.
    public let proposed: Data?
    /// The previous template output (from the base mirror), if known.
    public let base: Data?
    /// The new template output, if it's text. Nil for removed files.
    public let templateOutput: Data?

    /// Whether writing would change the file on disk (or move it).
    public var changesDisk: Bool {
        return previousPath != nil || current != proposed
    }

    /// Whether the template's own output for this file changed.
    public var templateChanged: Bool {
        return base != templateOutput
    }
}
