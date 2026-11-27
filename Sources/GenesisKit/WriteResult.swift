import Foundation
import PathKit

public struct FileResult: Equatable {
    public let path: Path
    public let state: State

    public init(path: Path, state: State) {
        self.path = path
        self.state = state
    }

    public enum State: String, CaseIterable, Equatable {
        case created
        case modified
        case unchanged
        case removed
        /// Both the template and the user changed the file; the changes
        /// merged cleanly.
        case merged
        /// Overlapping changes; the file now contains conflict markers.
        case conflicted
        /// The user's version was kept and the template update not applied.
        case skipped
        case keptOrphan = "kept_orphan"
    }
}

public struct WriteResult {
    public let files: [FileResult]
    public let created: [FileResult]
    public let modified: [FileResult]
    public let unchanged: [FileResult]
    public let removed: [FileResult]
    public let merged: [FileResult]
    public let conflicted: [FileResult]
    public let skipped: [FileResult]
    public let keptOrphans: [FileResult]
    /// Conflicts left for a person or agent to resolve, also written to
    /// `conflictReportPath`. Nil when the generation had none.
    public let conflictReport: ConflictReport?
    public let conflictReportPath: Path?

    public init(files: [FileResult], conflictReport: ConflictReport? = nil, conflictReportPath: Path? = nil) {
        self.conflictReport = conflictReport
        self.conflictReportPath = conflictReportPath
        self.files = files
        self.created = files.filter { $0.state == .created }
        self.modified = files.filter { $0.state == .modified }
        self.unchanged = files.filter { $0.state == .unchanged }
        self.removed = files.filter { $0.state == .removed }
        self.merged = files.filter { $0.state == .merged }
        self.conflicted = files.filter { $0.state == .conflicted }
        self.skipped = files.filter { $0.state == .skipped }
        self.keptOrphans = files.filter { $0.state == .keptOrphan }
    }

    public var hasChanged: Bool {
        return files.contains { $0.state != .unchanged }
    }

    public var description: String {
        let labels: [(String, Int)] = [
            ("created", created.count),
            ("modified", modified.count),
            ("unchanged", unchanged.count),
            ("removed", removed.count),
            ("merged", merged.count),
            ("conflicted", conflicted.count),
            ("kept local", skipped.count),
            ("kept orphans", keptOrphans.count),
        ]
        return labels
            .filter { $0.1 > 0 }
            .map { "\($0.1) \($0.0)" }
            .joined(separator: ", ")
    }

    public func changedDescription() -> String {
        var sections: [String] = []
        if !created.isEmpty {
            sections.append("Created:\n  " + created.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !modified.isEmpty {
            sections.append("Modified:\n  " + modified.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !removed.isEmpty {
            sections.append("Removed:\n  " + removed.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !merged.isEmpty {
            sections.append("Merged with local changes:\n  " + merged.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !conflicted.isEmpty {
            sections.append("Conflicts (resolve the markers):\n  " + conflicted.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !skipped.isEmpty {
            sections.append("Kept local changes (template update not applied):\n  " +
                skipped.map { $0.path.string }.joined(separator: "\n  "))
        }
        if !keptOrphans.isEmpty {
            sections.append("Kept locally modified orphans (manual cleanup needed):\n  " +
                keptOrphans.map { $0.path.string }.joined(separator: "\n  "))
        }
        return sections.joined(separator: "\n\n")
    }
}
