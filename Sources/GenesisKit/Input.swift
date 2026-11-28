
import Foundation
import SwiftCLI

public extension Input {

    static func readOption(options: [String], prompt: String, defaultValue: String? = nil) -> String {
        let optionsString = options.enumerated()
            .map { "  \($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        let prompt = "\(prompt)\n\(optionsString)"

        let validation = Validation<String>.custom("") { input in
            if input.isEmpty, defaultValue != nil {
                return true
            }
            if let index = Int(input), index > 0, index <= options.count {
                return true
            }
            return options.contains(input)
        }
        let errorResponse: InputReader<String>.ErrorResponse = { _, _ in
            WriteStream.stderr.print("You must respond with one of the following:\n\(optionsString)")
        }

        let value = Input.readObject(prompt: prompt, secure: false, validation: [validation], errorResponse: errorResponse)
        if value.isEmpty, let defaultValue = defaultValue {
            return defaultValue
        } else if options.contains(value) {
            return value
        } else if let index = Int(value) {
            return options[index - 1]
        } else {
            return value
        }
    }
}
