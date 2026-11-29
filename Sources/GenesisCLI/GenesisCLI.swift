import Foundation
import SwiftCLI

public class GenesisCLI {

    public static let version = "0.8.0"
    let cli: CLI
    let stream: Streams

    public init(stream: Streams = .default) {
        self.stream = stream
        let generateCommand = GenerateCommand(stream: stream)
        cli = CLI(name: "genesis", version: GenesisCLI.version, description: "genesis templater", commands: [
            generateCommand,
            DiffCommand(stream: stream),
            TestCommand(stream: stream),
        ])
//        cli.router = SingleCommandRouter(command: generateCommand)
    }

    public func run(arguments: [String]? = nil) -> Int32 {
        if let arguments = arguments {
            return cli.go(with: arguments)
        } else {
            return cli.go()
        }
    }
}
