import Foundation
import GenesisKit
import PathKit
import Stencil
import SwiftCLI

/// Generates every variant declared in a template's `variants:` dictionary,
/// runs its `post_gen` and `verify` hooks, and reports which variants passed.
class TestCommand: Command {

    let name = "test"
    let shortDescription = "Generates each of the template's variants and runs its post_gen and verify commands. Exits 1 if any variant fails"

    let templatePath = Param<String>()

    let variantNames = VariadicKey<String>("--variant", description: "Only test this variant. Can be passed more than once")

    let destinationPath = Key<String>("-d", "--destination", description: "Directory to generate into, with each variant in <destination>/<variant>. Each variant directory is deleted before it's generated. Defaults to a temporary directory that is removed afterwards")

    let noVerify = Flag("--no-verify", description: "Only generate and run post_gen, skipping the verify command")

    let stream: Streams

    init(stream: Streams) {
        self.stream = stream
    }

    struct Outcome {
        let variant: String
        let failure: String?
    }

    func execute() throws {
        let templatePath = Path(self.templatePath.value).absolute()
        let template = try GenesisTemplate(path: templatePath)

        guard !template.variants.isEmpty else {
            throw CLI.Error(message: "\(template.name) has no variants to test. Add a `variants:` dictionary to \(templatePath.lastComponent)")
        }

        let variants = try selectedVariants(of: template)

        let temporaryRoot: Path?
        let root: Path
        if let destination = destinationPath.value {
            temporaryRoot = nil
            root = Path(destination).absolute()
        } else {
            let path = Path(NSTemporaryDirectory()) + "genesis-test-\(UUID().uuidString)"
            temporaryRoot = path
            root = path
        }
        defer {
            if let temporaryRoot = temporaryRoot {
                try? temporaryRoot.delete()
            }
        }

        var outcomes: [Outcome] = []
        for variant in variants {
            stream.out <<< "\n▶ \(template.name)/\(variant.name)\(variant.description.map { " — \($0)" } ?? "")"
            let failure: String?
            do {
                try test(variant, of: template, in: root + variant.name)
                failure = nil
            } catch {
                failure = Self.describe(error)
                stream.error <<< "❌ \(template.name)/\(variant.name): \(failure!)"
            }
            outcomes.append(Outcome(variant: variant.name, failure: failure))
        }

        stream.out <<< "\n\(template.name) variants:"
        for outcome in outcomes {
            if let failure = outcome.failure {
                stream.out <<< "  ❌ \(outcome.variant): \(failure)"
            } else {
                stream.out <<< "  ✅ \(outcome.variant)"
            }
        }

        let failed = outcomes.filter { $0.failure != nil }.count
        if failed > 0 {
            throw CLI.Error(message: "\n\(failed) of \(outcomes.count) variant\(outcomes.count == 1 ? "" : "s") failed")
        }
        stream.out <<< "\nAll \(outcomes.count) variant\(outcomes.count == 1 ? "" : "s") passed"
    }

    func selectedVariants(of template: GenesisTemplate) throws -> [Variant] {
        let names = variantNames.value
        guard !names.isEmpty else { return template.variants }
        let unknown = names.filter { name in !template.variants.contains { $0.name == name } }
        if !unknown.isEmpty {
            let available = template.variants.map { $0.name }.joined(separator: ", ")
            throw CLI.Error(message: "Unknown variant\(unknown.count == 1 ? "" : "s") \(unknown.joined(separator: ", ")). \(template.name) has: \(available)")
        }
        return template.variants.filter { names.contains($0.name) }
    }

    /// Generates one variant into a fresh directory and runs its hooks.
    func test(_ variant: Variant, of template: GenesisTemplate, in destination: Path) throws {
        if destination.exists {
            try destination.delete()
        }
        try destination.mkpath()

        let result = try TemplateGenerator(template: template).generate(context: variant.options, interactive: false)
        let hooks = HookRunner(stream: stream)

        if let preGen = template.section.preGen, !preGen.isEmpty {
            try hooks.run(label: "pre-gen", command: preGen, in: destination)
        }

        // The directory is empty, so nothing can conflict.
        let writeResult = try result.writeFiles(
            path: destination,
            genesisVersion: GenesisCLI.version,
            onConflict: .overwrite
        )
        stream.out <<< writeResult.description

        if let postGen = template.section.postGen, !postGen.isEmpty {
            try hooks.run(label: "post-gen", command: postGen, in: destination)
        }

        if !noVerify.value {
            if let verify = template.section.verify, !verify.isEmpty {
                try hooks.run(label: "verify", command: verify, in: destination)
            } else {
                stream.out <<< "No verify command in the template, so only generation was tested"
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
            case let error as TemplateSyntaxError:
                return "Stencil template syntax error: \(error.description)"
            case let error as TemplateDoesNotExist:
                return "Stencil template not found: \(error.description)"
            case let error as CustomStringConvertible:
                return error.description
            default:
                return error.localizedDescription
        }
    }
}
