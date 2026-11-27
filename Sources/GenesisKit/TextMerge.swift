import Foundation

/// Line-based 3-way merge of a generated file. Uses `git merge-file --diff3`
/// so the conflict markers are the familiar git ones (including the `|||||||`
/// base section). If git isn't available, overlapping changes fall back to a
/// whole-file two-way conflict block, so a text conflict always produces
/// markers.
enum TextMerge {
    static let oursLabel = "yours"
    static let baseLabel = "base"
    static let theirsLabel = "template"

    enum Outcome: Equatable {
        /// Both sides' changes applied without overlap.
        case clean(String)
        /// Overlapping changes; the text contains conflict markers.
        case conflicted(String)
    }

    /// - Parameter base: the previous generation's output, or nil when there is
    ///   none (a first-generation collision, or a manifest from before the
    ///   object store existed).
    static func merge(ours: String, base: String?, theirs: String) -> Outcome {
        if let base = base, let result = gitMergeFile(ours: ours, base: base, theirs: theirs) {
            return result
        }
        return .conflicted(wholeFileConflict(ours: ours, theirs: theirs))
    }

    static func wholeFileConflict(ours: String, theirs: String) -> String {
        func terminated(_ string: String) -> String {
            string.isEmpty || string.hasSuffix("\n") ? string : string + "\n"
        }
        return "<<<<<<< \(oursLabel)\n" + terminated(ours) +
            "=======\n" + terminated(theirs) +
            ">>>>>>> \(theirsLabel)\n"
    }

    /// True if `text` still contains an unresolved conflict block.
    static func containsConflictMarkers(_ text: String) -> Bool {
        var sawStart = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("<<<<<<< ") || line == "<<<<<<<" {
                sawStart = true
            } else if sawStart, line.hasPrefix(">>>>>>> ") || line == ">>>>>>>" {
                return true
            }
        }
        return false
    }

    /// Returns nil if git couldn't be run, so the caller can fall back.
    private static func gitMergeFile(ours: String, base: String, theirs: String) -> Outcome? {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("genesis-merge-\(UUID().uuidString)")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        defer { try? fileManager.removeItem(at: directory) }

        let oursURL = directory.appendingPathComponent("ours")
        let baseURL = directory.appendingPathComponent("base")
        let theirsURL = directory.appendingPathComponent("theirs")
        do {
            try ours.write(to: oursURL, atomically: true, encoding: .utf8)
            try base.write(to: baseURL, atomically: true, encoding: .utf8)
            try theirs.write(to: theirsURL, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "git", "merge-file", "-p", "--diff3",
            "-L", oursLabel, "-L", baseLabel, "-L", theirsLabel,
            oursURL.path, baseURL.path, theirsURL.path,
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        // git merge-file exits 0 for a clean merge, 1...127 with the number of
        // conflicts, and 255 on error. `env` exits 127 when git is missing,
        // which is told apart by the empty output.
        let status = process.terminationStatus
        guard let merged = String(data: data, encoding: .utf8) else { return nil }
        if status == 0 { return .clean(merged) }
        if status == 127, data.isEmpty { return nil }
        if status > 0, status < 128 { return .conflicted(merged) }
        return nil
    }
}
