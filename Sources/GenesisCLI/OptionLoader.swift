import Foundation
import GenesisKit
import PathKit
import SwiftCLI
import Yams

/// Option and flag handling shared by `generate` and `diff`.
enum OptionLoader {

    /// Builds the starting context from env vars matching declared options,
    /// then the `--option-path` file, then the `--options` argument. Prompts
    /// and `value` defaults are applied later by the generator.
    static func context(for template: GenesisTemplate, optionPath: String?, options: String?) throws -> GenesisKit.Context {
        let declaredOptionNames = Set(template.section.options.map { $0.name })
        var context: GenesisKit.Context = [:]

        // Only env vars matching a declared option, to avoid leaking the full
        // shell environment into the manifest.
        for (key, value) in ProcessInfo.processInfo.environment where declaredOptionNames.contains(key) {
            context[key] = value
        }

        if let optionPath = optionPath {
            let path = Path(optionPath)
            if !path.exists {
                throw CLI.Error(message: "Option path \(optionPath) doesn't exist")
            }
            let string: String = try path.read()
            guard let dictionary = try Yams.load(yaml: string) as? [String: Any] else {
                throw CLI.Error(message: "Option path decoding failed")
            }
            for (key, value) in dictionary {
                context[key] = value
            }
        }

        if let options = options {
            for (key, value) in try CommandLineOptionsParser.parse(options) {
                context[key] = value
            }
        }
        return context
    }

    /// Parses `--on-conflict`, defaulting to merge.
    static func resolution(_ raw: String?) throws -> ConflictResolution {
        guard let raw = raw else { return .merge }
        switch raw.lowercased() {
            case "merge": return .merge
            case "prompt": return .prompt
            case "overwrite": return .overwrite
            case "keep": return .keep
            case "error": return .error
            default:
                throw CLI.Error(message: "Unknown --on-conflict mode: \(raw). Expected one of: merge, prompt, overwrite, keep, error.")
        }
    }

    static func track(track: Bool, noTrack: Bool) -> Bool? {
        return track ? true : noTrack ? false : nil
    }
}
