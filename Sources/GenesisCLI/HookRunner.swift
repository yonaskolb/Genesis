import Foundation
import PathKit
import SwiftCLI

struct HookError: Error, CustomStringConvertible {
    let label: String
    let status: Int32

    var description: String {
        return "\(label) failed with exit code \(status)"
    }
}

/// Runs template-declared hooks (`pre_gen` / `post_gen` / `verify`) and the
/// `--resolver` command.
///
/// The command is executed via `/bin/bash -c` in the given directory with the
/// user's full shell privileges. Hook strings come from the template manifest,
/// not user input — so anyone running a template is trusting that template's
/// author. Don't run a template from an untrusted source without reading its
/// hooks.
struct HookRunner {

    let stream: Streams

    /// Throws `HookError` when the command exits non-zero.
    func run(
        label: String,
        command: String,
        in directory: Path,
        input: String? = nil,
        environment: [String: String] = [:]
    ) throws {
        stream.out <<< "\nRunning \(label): \(command)"
        let process = Process()
        process.launchPath = "/bin/bash"
        process.arguments = ["-c", command]
        process.currentDirectoryPath = directory.string
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        var inputPipe: Pipe?
        if input != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inputPipe = pipe
        }
        try process.run()
        if let input = input, let pipe = inputPipe {
            pipe.fileHandleForWriting.write(Data(input.utf8))
            pipe.fileHandleForWriting.closeFile()
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw HookError(label: label, status: process.terminationStatus)
        }
    }
}
