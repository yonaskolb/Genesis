import Foundation
import GenesisKit
import PathKit
import Stencil
import SwiftCLI

/// Shows what `generate` would do to the destination, without writing.
class DiffCommand: Command {

    let name = "diff"
    let shortDescription = "Shows what generating would change, without writing anything. Exits 1 if anything would change"

    let templatePath = Param<String>()

    let optionPath = Key<String>("-p", "--option-path", description: "Path to a yaml or json file containing options")

    let destinationPath = Key<String>("-d", "--destination", description: "Path to the directory generate would write to. Defaults to the current directory")

    let optionsArgument = Key<String>("-o", "--options", description: "Provide option overrides, in the format --options \"option1: value 1, option2: [value 2, value 3]\". Escape literal commas as \\,.")

    let nonInteractive = Flag("-n", "--non-interactive", description: "Do not prompt for required options")

    let onConflict = Key<String>("--on-conflict", description: "Show conflicts as this mode of generate would resolve them: merge (default), overwrite or keep. prompt and error are shown as merge")

    let track = Flag("--track", description: "Diff as a tracked generation. Overrides the template's track setting")

    let noTrack = Flag("--no-track", description: "Diff as an untracked generation. Overrides the template's track setting")

    let stat = Flag("--stat", description: "Only list the files that would change, without diffs")

    let templateOnly = Flag("--template-only", description: "Show how the template's own output changed since the last generation, ignoring local edits")

    let stream: Streams

    init(stream: Streams) {
        self.stream = stream
    }

    func execute() throws {
        let templatePath = Path(self.templatePath.value).absolute()
        let destinationPath = self.destinationPath.value.flatMap { Path($0) }?.absolute() ?? Path().absolute()

        let template = try GenesisTemplate(path: templatePath)
        let context = try OptionLoader.context(for: template, optionPath: optionPath.value, options: optionsArgument.value)
        let result: GenerationResult
        do {
            result = try TemplateGenerator(template: template).generate(context: context, interactive: !nonInteractive.value)
        } catch let error as TemplateSyntaxError {
            throw CLI.Error(message: "Stencil template syntax error: \(error.description)")
        } catch let error as TemplateDoesNotExist {
            throw CLI.Error(message: "Stencil template not found: \(error.description)")
        }

        let changes = try result.plan(
            path: destinationPath,
            onConflict: OptionLoader.resolution(onConflict.value),
            track: OptionLoader.track(track: track.value, noTrack: noTrack.value)
        )

        let shown: [(label: String, change: PlannedChange)] = templateOnly.value
            ? changes.filter { $0.templateChanged }.map { (templateLabel($0), $0) }
            : changes.filter { $0.changesDisk || $0.state == .conflicted }.map { (label($0), $0) }

        if shown.isEmpty {
            stream.out <<< (templateOnly.value ? "The template's output hasn't changed" : "Nothing would change")
            return
        }

        let pad = shown.map { $0.label.count }.max() ?? 0
        for (label, change) in shown {
            let path = change.previousPath.map { "\($0.string) → \(change.path.string)" } ?? change.path.string
            stream.out <<< "  \(label.padding(toLength: pad, withPad: " ", startingAt: 0))  \(path)"
        }

        if !stat.value {
            for (_, change) in shown {
                let diff: String
                if templateOnly.value {
                    diff = unifiedDiff(old: change.base, oldPath: change.path.string, new: change.templateOutput, newPath: change.path.string)
                } else {
                    let oldPath = change.previousPath ?? change.path
                    let old = change.previousPath != nil ? change.previousCurrent : change.current
                    diff = unifiedDiff(old: old, oldPath: oldPath.string, new: change.proposed, newPath: change.path.string)
                }
                if !diff.isEmpty {
                    stream.out <<< ""
                    stream.out <<< diff.trimmingCharacters(in: .newlines)
                }
            }
        }

        let summary = templateOnly.value
            ? "\n\(shown.count) file\(shown.count == 1 ? "" : "s") changed in the template's output"
            : "\n\(shown.count) file\(shown.count == 1 ? "" : "s") would change"
        stream.out <<< summary
        throw CLI.Error(exitStatus: 1)
    }

    private func label(_ change: PlannedChange) -> String {
        switch change.state {
            case .created: return "create"
            case .modified: return "update"
            case .removed: return "delete"
            case .renamed: return "rename"
            case .merged: return "merge"
            case .conflicted: return "conflict"
            case .skipped: return "kept local"
            case .keptOrphan: return "kept orphan"
            case .unchanged: return "unchanged"
        }
    }

    private func templateLabel(_ change: PlannedChange) -> String {
        if change.base == nil { return "added" }
        if change.templateOutput == nil { return change.state == .removed || change.state == .keptOrphan ? "removed" : "binary" }
        return "changed"
    }

    /// A unified diff of two versions via `git diff --no-index`, labelled
    /// `a/<oldPath>` and `b/<newPath>`. Nil content means the file is absent.
    private func unifiedDiff(old: Data?, oldPath: String, new: Data?, newPath: String) -> String {
        let fileManager = FileManager.default
        let directory = Path(fileManager.temporaryDirectory.path) + "genesis-diff-\(UUID().uuidString)"
        defer { try? directory.delete() }

        func stage(_ data: Data?, _ side: String, _ relPath: String) throws -> String {
            guard let data = data else { return "/dev/null" }
            let path = directory + side + relPath
            try path.parent().mkpath()
            try path.write(data)
            return "\(side)/\(relPath)"
        }

        do {
            let oldArg = try stage(old, "a", oldPath)
            let newArg = try stage(new, "b", newPath)
            try directory.mkpath()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            var arguments = ["git", "diff", "--no-index", "--no-prefix"]
            arguments.append(isatty(STDOUT_FILENO) != 0 ? "--color=always" : "--color=never")
            arguments += ["--", oldArg, newArg]
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: directory.string)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // git diff --no-index exits 1 when the files differ.
            guard process.terminationStatus <= 1 else { return "(couldn't diff \(newPath): git failed)" }
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return "(couldn't diff \(newPath): \(error))"
        }
    }
}
