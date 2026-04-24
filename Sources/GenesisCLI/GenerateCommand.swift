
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

    let verify = Flag("--verify", description: "Run the template's verify command in the destination directory after generation")

    let stream: Streams

    init(stream: Streams) {
        self.stream = stream
    }

    func execute() throws {
        let templatePath = Path(self.templatePath.value).absolute()
        let destinationPath = self.destinationPath.value.flatMap { Path($0) }?.absolute() ?? Path()

        var context: GenesisKit.Context = [:]

        // extract options from env
        context = ProcessInfo.processInfo.environment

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

        let template = try GenesisTemplate(path: templatePath)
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

        try result.writeFiles(path: destinationPath)

        let filePaths = result.files.map { "  \($0.path.string)" }.joined(separator: "\n")

        stream.out <<< "Generated files:\n\(filePaths)"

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
