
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

    let onConflict = Key<String>("--on-conflict", description: "How to resolve conflicts when the destination has diverged from the previous generation: prompt, overwrite, keep, or error. Defaults to prompt (or error when --non-interactive is set).")

    let verify = Flag("--verify", description: "Run the template's verify command in the destination directory after generation")

    let stream: Streams

    init(stream: Streams) {
        self.stream = stream
    }

    func execute() throws {
        let templatePath = Path(self.templatePath.value).absolute()
        let destinationPath = self.destinationPath.value.flatMap { Path($0) }?.absolute() ?? Path()

        let template = try GenesisTemplate(path: templatePath)
        let declaredOptionNames = Set(template.section.options.map { $0.name })

        var context: GenesisKit.Context = [:]

        // extract options from env — only those matching a declared option,
        // to avoid leaking the full shell environment into the manifest.
        for (key, value) in ProcessInfo.processInfo.environment where declaredOptionNames.contains(key) {
            context[key] = value
        }

        // extract options from option path
        if let optionPath = optionPath.value {
            let path = Path(optionPath)
            if !path.exists {
                stream.out <<< "Option path \(optionPath) doesn't exist"
                exit(1)
            }
            let string: String = try path.read()
            guard let dictionary = try Yams.load(yaml: string) as? [String: Any] else {
                stream.out <<< "Option path decoding failed"
                exit(1)
            }

            for (key, value) in dictionary {
                context[key] = value
            }
        }

        // extract options from options argument
        if let commandLineOptions = optionsArgument.value {
            for (key, value) in try CommandLineOptionsParser.parse(commandLineOptions) {
                context[key] = value
            }
        }

        let generator = try TemplateGenerator(template: template)
        let result: GenerationResult
        do {
            result = try generator.generate(context: context, interactive: !nonInteractive.value)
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

        // Conflict-resolution policy: explicit `--on-conflict` always wins.
        // Otherwise default to `.error` when running non-interactively (so CI
        // never silently destroys user changes) and `.prompt` interactively.
        let resolution: ConflictResolution
        if let raw = onConflict.value {
            switch raw.lowercased() {
                case "prompt": resolution = .prompt
                case "overwrite": resolution = .overwrite
                case "keep": resolution = .keep
                case "error": resolution = .error
                default:
                    stream.error <<< "Unknown --on-conflict mode: \(raw). Expected one of: prompt, overwrite, keep, error."
                    exit(1)
            }
        } else {
            resolution = nonInteractive.value ? .error : .prompt
        }

        let writeResult: WriteResult
        do {
            writeResult = try result.writeFiles(
                path: destinationPath,
                genesisVersion: GenesisCLI.version,
                onConflict: resolution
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

    /// Runs a template-declared hook (`pre_gen` / `post_gen` / `verify`).
    ///
    /// The command is executed via `/bin/bash -c` in the destination directory
    /// with the user's full shell privileges. Hook strings come from the
    /// template manifest, not user input — so anyone running `genesis generate`
    /// against a template is trusting that template's author. Don't run a
    /// template from an untrusted source without reading its hooks.
    private func runHook(label: String, command: String, in directory: Path) throws {
        stream.out <<< "\nRunning \(label): \(command)"
        let process = Process()
        process.launchPath = "/bin/bash"
        process.arguments = ["-c", command]
        process.currentDirectoryPath = directory.string
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            stream.error <<< "\(label) failed with exit code \(process.terminationStatus)"
            exit(process.terminationStatus)
        }
    }
}
