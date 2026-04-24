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
        case keptOrphan = "kept_orphan"
    }
}

public struct WriteResult {
    public let files: [FileResult]
    public let created: [FileResult]
    public let modified: [FileResult]
    public let unchanged: [FileResult]
    public let removed: [FileResult]
    public let keptOrphans: [FileResult]

    public init(files: [FileResult]) {
        self.files = files
        self.created = files.filter { $0.state == .created }
        self.modified = files.filter { $0.state == .modified }
        self.unchanged = files.filter { $0.state == .unchanged }
        self.removed = files.filter { $0.state == .removed }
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
        if !keptOrphans.isEmpty {
            sections.append("Kept locally modified orphans (manual cleanup needed):\n  " +
                keptOrphans.map { $0.path.string }.joined(separator: "\n  "))
        }
        return sections.joined(separator: "\n\n")
    }
}
