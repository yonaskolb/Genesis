
import Foundation
import GenesisKit
import PathKit
import Stencil
import SwiftCLI
import Yams

class GenerateCommand: Command {

    let name = "generate"
    let shortDescription = "Generates files based on a template"

    let templatePath = Param<String>()

    let optionPath = Key<String>("-p", "--option-path", description: "Path to a yaml or json file containing options")

    let destinationPath = Key<String>("-d", "--destination", description: "Path to the directory where output will be generated. Defaults to the current directory")

    let optionsArgument = Key<String>("-o", "--options", description: "Provide option overrides, in the format --options \"option1: value 1, option2: [value 2, value 3]\". Escape literal commas as \\,.")

    let nonInteractive = Flag("-n", "--non-interactive", description: "Do not prompt for required options")

    let askAll = Flag("-a", "--ask-all", description: "Also ask options that have a default value, offering it as the default answer. Without this, defaults are used without asking")

    let onConflict = Key<String>("--on-conflict", description: "How to resolve files where both the template and local edits changed the same lines: merge (write conflict markers and a report to .genesis/conflicts), prompt, overwrite, keep, or error. Defaults to merge. Non-overlapping changes are always merged, except with overwrite.")

    let resolver = Key<String>("--resolver", description: "Command to run when conflicts remain after generating, e.g. \"claude -p\". It runs in the destination with resolution instructions on stdin and the report path in $GENESIS_CONFLICT_REPORT.")

    let track = Flag("--track", description: "Record this generation in .genesis/ so later regenerations can merge and remove old files. Overrides the template's track setting")

    let noTrack = Flag("--no-track", description: "Don't record this generation in .genesis/, e.g. for generating one of many components. Overrides the template's track setting")

    let verify = Flag("--verify", description: "Run the template's verify command in the destination directory after generation")

    let stream: Streams

    init(stream: Streams) {
        self.stream = stream
    }

    func execute() throws {
        let templatePath = Path(self.templatePath.value).absolute()
        let destinationPath = self.destinationPath.value.flatMap { Path($0) }?.absolute() ?? Path()

        let template = try GenesisTemplate(path: templatePath)

        let context = try OptionLoader.context(
            for: template,
            optionPath: optionPath.value,
            options: optionsArgument.value
        )

        let generator = try TemplateGenerator(template: template)
        let result: GenerationResult
        do {
            result = try generator.generate(context: context, interactive: !nonInteractive.value, askAll: askAll.value)
        } catch let error as TemplateSyntaxError {
            stream.error <<< "Stencil template syntax error: \(error.description)"
            exit(1)
        } catch let error as TemplateDoesNotExist {
            stream.error <<< "Stencil template not found: \(error.description)"
            exit(1)
        }

        // pre-gen hook: make sure the destination dir exists so the command
        // has somewhere to run, then execute it.
        if let preGen = template.section.preGen, !preGen.isEmpty {
            try destinationPath.mkpath()
            try runHook(label: "pre-gen", command: preGen, in: destinationPath)
        }

        // Conflict-resolution policy: explicit `--on-conflict` wins, otherwise
        // merge. Merging never loses either side: overlapping changes become
        // conflict markers, and the command exits non-zero until they're
        // resolved.
        let resolution = try OptionLoader.resolution(onConflict.value)

        let writeResult: WriteResult
        do {
            writeResult = try result.writeFiles(
                path: destinationPath,
                genesisVersion: GenesisCLI.version,
                onConflict: resolution,
                track: OptionLoader.track(track: track.value, noTrack: noTrack.value)
            )
        } catch let error as ConflictsError {
            stream.error <<< error.description
            exit(1)
        }

        stream.out <<< writeResult.description
        let changes = writeResult.changedDescription()
        if !changes.isEmpty {
            stream.out <<< ""
            stream.out <<< changes
        }

        if let report = writeResult.conflictReport, let reportPath = writeResult.conflictReportPath {
            try handleConflicts(report: report, reportPath: reportPath, destination: destinationPath)
        }

        if let postGen = template.section.postGen, !postGen.isEmpty {
            try runHook(label: "post-gen", command: postGen, in: destinationPath)
        }

        if verify.value {
            guard let verifyCommand = template.section.verify, !verifyCommand.isEmpty else {
                stream.out <<< "--verify was passed but template has no `verify` property"
                return
            }
            try runHook(label: "verify", command: verifyCommand, in: destinationPath)
            stream.out <<< "Verify succeeded"
        }
    }

    /// Runs the `--resolver` command if there is one, then reports what's
    /// still unresolved. Exits non-zero while conflict markers remain, so
    /// post-gen and verify hooks don't run against a half-merged tree.
    private func handleConflicts(report: ConflictReport, reportPath: Path, destination: Path) throws {
        let relativeReportPath = reportPath.string.hasPrefix(destination.string + "/")
            ? String(reportPath.string.dropFirst(destination.string.count + 1))
            : reportPath.string
        var remaining = report.conflicts

        if let resolver = resolver.value, !resolver.isEmpty {
            try runHook(
                label: "resolver",
                command: resolver,
                in: destination,
                input: report.agentPrompt(reportPath: relativeReportPath),
                environment: ["GENESIS_CONFLICT_REPORT": reportPath.string]
            )
            remaining = try ConflictReport.refresh(at: reportPath, destination: destination)
            let resolvedCount = report.conflicts.count - remaining.count
            stream.out <<< "\nResolver resolved \(resolvedCount) of \(report.conflicts.count) conflict\(report.conflicts.count == 1 ? "" : "s")"
        }

        guard !remaining.isEmpty else { return }
        stream.out <<< "\nUnresolved conflicts (details in \(relativeReportPath)):"
        for entry in remaining {
            let label = entry.status == .conflictMarkers ? "markers" : "kept local"
            stream.out <<< "  \(label.padding(toLength: 10, withPad: " ", startingAt: 0))  \(entry.path)"
        }
        if remaining.contains(where: { $0.status == .conflictMarkers }) {
            stream.error <<< "\nResolve the conflict markers, or re-run with --resolver \"claude -p\" to have an agent do it."
            exit(1)
        }
    }

    /// Runs a hook via `HookRunner`, exiting with its status if it fails.
    private func runHook(
        label: String,
        command: String,
        in directory: Path,
        input: String? = nil,
        environment: [String: String] = [:]
    ) throws {
        do {
            try HookRunner(stream: stream).run(label: label, command: command, in: directory, input: input, environment: environment)
        } catch let error as HookError {
            stream.error <<< error.description
            exit(error.status)
        }
    }
}
