import Foundation
import PathKit

/// Machine-readable description of every conflict a generation left behind,
/// written to `.genesis/conflicts/{templateName}.json`. It carries everything
/// an agent (or a person) needs to resolve the conflicts: the three versions
/// of each file as object-store paths, the template file that produced it,
/// and the options the template was rendered with.
///
/// The report is rewritten on every generation and deleted when a generation
/// produces no conflicts. `refresh` drops entries that have since been
/// resolved on disk.
public struct ConflictReport {
    public var template: String
    public var templatePath: String?
    public var genesisVersion: String
    public var options: [String: Any]
    public var conflicts: [Entry]

    public struct Entry: Codable, Equatable {
        public enum Status: String, Codable {
            /// The file on disk now contains conflict markers that need resolving.
            case conflictMarkers = "conflict_markers"
            /// The file was left as the user had it and the template version
            /// was not applied: binary content, or an orphan the user edited.
            case keptLocal = "kept_local"
        }

        public var path: String
        /// Set when the template moved this file from another path; local
        /// edits from that path were merged in here and it was deleted.
        public var previousPath: String?
        public var reason: Conflict.Reason
        public var status: Status
        /// Template file that produced this path, relative to the template's
        /// directory. Nil for inline `contents:` files and orphans.
        public var source: String?
        /// Paths relative to the destination of readable copies of the
        /// previous template output, the user's version before the merge,
        /// and the new template output. Nil when that version doesn't exist
        /// or isn't text.
        public var base: String?
        public var ours: String?
        public var theirs: String?

        public init(
            path: String,
            reason: Conflict.Reason,
            status: Status,
            source: String? = nil,
            base: String? = nil,
            ours: String? = nil,
            theirs: String? = nil
        ) {
            self.path = path
            self.reason = reason
            self.status = status
            self.source = source
            self.base = base
            self.ours = ours
            self.theirs = theirs
        }

        enum CodingKeys: String, CodingKey {
            case path
            case previousPath = "previous_path"
            case reason
            case status
            case source
            case base
            case ours
            case theirs
        }

        var copyPaths: [String] {
            return [base, ours, theirs].compactMap { $0 }
        }
    }

    public init(
        template: String,
        templatePath: String?,
        genesisVersion: String,
        options: [String: Any],
        conflicts: [Entry]
    ) {
        self.template = template
        self.templatePath = templatePath
        self.genesisVersion = genesisVersion
        self.options = options
        self.conflicts = conflicts.sorted { $0.path < $1.path }
    }

    public static func path(in destination: Path, templateName: String) -> Path {
        return destination + ".genesis/conflicts/\(templateName).json"
    }

    /// Where the readable base/ours/theirs copies for a template's conflicts
    /// live: `.genesis/conflicts/{template}/{base|ours|theirs}/<path>`.
    public static func copiesDirectory(in destination: Path, templateName: String) -> Path {
        return destination + ".genesis/conflicts/\(templateName)"
    }

    public static func read(from path: Path) throws -> ConflictReport? {
        guard path.exists else { return nil }
        let data: Data = try path.read()
        return try JSONDecoder().decode(ConflictReport.self, from: data)
    }

    public func write(to path: Path) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if #available(macOS 10.15, *) {
            // Copy paths are meant to be read, so keep `/` unescaped.
            encoder.outputFormatting.insert(.withoutEscapingSlashes)
        }
        let data = try encoder.encode(self)
        try path.parent().mkpath()
        try path.write(data)
    }

    /// Re-reads the report at `path`, drops entries that are resolved on disk
    /// (marker files with no markers left, orphans that were deleted), and
    /// rewrites it — or deletes it if nothing is left. Returns what remains.
    @discardableResult
    public static func refresh(at path: Path, destination: Path) throws -> [Entry] {
        guard var report = try read(from: path) else { return [] }
        let previous = report.conflicts
        report.conflicts = report.conflicts.filter { entry in
            let file = destination + entry.path
            switch (entry.status, entry.reason) {
                case (.conflictMarkers, _):
                    guard file.isFile, let text: String = try? file.read() else { return false }
                    return TextMerge.containsConflictMarkers(text)
                case (.keptLocal, .divergedOrphan):
                    return file.exists
                case (.keptLocal, _):
                    return true
            }
        }
        // Delete the copies of resolved entries.
        let remainingPaths = Set(report.conflicts.map { $0.path })
        for entry in previous where !remainingPaths.contains(entry.path) {
            for copy in entry.copyPaths {
                try? (destination + copy).delete()
            }
        }
        if report.conflicts.isEmpty {
            try path.delete()
            let copies = copiesDirectory(in: destination, templateName: report.template)
            if copies.exists {
                try copies.delete()
            }
        } else {
            try report.write(to: path)
        }
        try GenesisDirectory.cleanUp(in: destination)
        return report.conflicts
    }

    /// Instructions for an agent asked to resolve the conflicts in this
    /// report. Passed on stdin to the `--resolver` command.
    public func agentPrompt(reportPath: String) -> String {
        var lines: [String] = []
        lines.append("""
        Genesis just regenerated files from the "\(template)" template into this directory, \
        and some of them conflict with local changes. Resolve every conflict below, \
        keeping the intent of the local changes while applying the template's update.

        The full conflict report is at \(reportPath). For each file it lists:
        - reason: user_edit (generated file edited locally and changed by the template), \
        collision (file existed but was never generated), or diverged_orphan (edited file \
        the template no longer produces).
        - status: conflict_markers (the file contains git diff3 markers: \
        <<<<<<< \(TextMerge.oursLabel), ||||||| \(TextMerge.baseLabel), =======, \
        >>>>>>> \(TextMerge.theirsLabel)) or kept_local (the file was left untouched \
        and the template version was not applied).
        - base, ours, theirs: full copies of the previous generated output, the local \
        version before merging, and the new template output.
        - source: the template file that produced it, relative to the template directory.
        - previous_path: set when the template moved the file (an option it depends on changed). \
        ours is the local version from the old path, which has been deleted.
        """)
        if let templatePath = templatePath {
            lines.append("The template is at \(templatePath). Read the source templates to understand what changed and why.")
        }
        lines.append("""

        Rules:
        - For conflict_markers files, edit the file so no conflict markers remain.
        - For diverged_orphan files, delete the file if it is no longer needed, otherwise leave it.
        - Do not modify anything under .genesis/.

        Conflicts:
        """)
        for entry in conflicts {
            var line = "- \(entry.path) (\(entry.reason.reportName), \(entry.status.rawValue))"
            if let previousPath = entry.previousPath {
                line += " moved from \(previousPath)"
            }
            if let source = entry.source {
                line += " from \(source)"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

extension Conflict.Reason {
    var reportName: String {
        switch self {
            case .userEdit: return "user_edit"
            case .collision: return "collision"
            case .divergedOrphan: return "diverged_orphan"
        }
    }

    init?(reportName: String) {
        switch reportName {
            case "user_edit": self = .userEdit
            case "collision": self = .collision
            case "diverged_orphan": self = .divergedOrphan
            default: return nil
        }
    }
}

extension Conflict.Reason: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let reason = Conflict.Reason(reportName: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown conflict reason \(string)")
        }
        self = reason
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(reportName)
    }
}

extension ConflictReport: Codable {
    enum CodingKeys: String, CodingKey {
        case template
        case templatePath = "template_path"
        case genesisVersion = "genesis_version"
        case options
        case conflicts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        template = try container.decode(String.self, forKey: .template)
        templatePath = try container.decodeIfPresent(String.self, forKey: .templatePath)
        genesisVersion = try container.decode(String.self, forKey: .genesisVersion)
        options = try container.decode([String: AnyCodable].self, forKey: .options).mapValues { $0.value }
        conflicts = try container.decode([Entry].self, forKey: .conflicts)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(template, forKey: .template)
        try container.encodeIfPresent(templatePath, forKey: .templatePath)
        try container.encode(genesisVersion, forKey: .genesisVersion)
        try container.encode(options.mapValues { AnyCodable($0) }, forKey: .options)
        try container.encode(conflicts, forKey: .conflicts)
    }
}
