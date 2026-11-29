import Foundation
import Yams

/// A named set of options declared in a template's `variants:` dictionary.
/// Each variant is one test generation of the template, run by `genesis test`.
///
/// ```yaml
/// variants:
///   minimal:
///     description: Every optional feature off
///     options:
///       name: Example
///       include_demo: false
/// ```
public struct Variant: Equatable {
    public var name: String
    public var description: String?
    public var options: Context

    public init(name: String, description: String? = nil, options: Context = [:]) {
        self.name = name
        self.description = description
        self.options = options
    }

    public static func == (lhs: Variant, rhs: Variant) -> Bool {
        return lhs.name == rhs.name
            && lhs.description == rhs.description
            && NSDictionary(dictionary: lhs.options).isEqual(to: rhs.options)
    }
}

public struct VariantError: Error, CustomStringConvertible, LocalizedError, Equatable {
    public let message: String

    public var description: String { return message }
    public var errorDescription: String? { return message }
}

extension Variant {

    /// Reads `variants:` from a manifest. Values are loaded the same way as an
    /// `--option-path` file, so a variant behaves exactly like passing its
    /// options with `-p`. Variants keep the order they're declared in.
    static func variants(fromManifest string: String) throws -> [Variant] {
        guard let root = try Yams.compose(yaml: string)?.mapping,
            let variantsNode = root["variants"] else {
            return []
        }
        guard let mapping = variantsNode.mapping else {
            throw VariantError(message: "`variants` must be a dictionary of variant names to variants")
        }

        let loaded = try Yams.load(yaml: string) as? [String: Any]
        let values = loaded?["variants"] as? [String: Any] ?? [:]

        return try mapping.keys.map { key in
            guard let name = key.string else {
                throw VariantError(message: "Variant names must be strings")
            }
            guard let variant = values[name] as? [String: Any] else {
                throw VariantError(message: "Variant `\(name)` must be a dictionary with an `options` dictionary")
            }
            let allowedKeys: Set<String> = ["description", "options"]
            if let unknown = variant.keys.filter({ !allowedKeys.contains($0) }).sorted().first {
                throw VariantError(message: "Variant `\(name)` has unknown key `\(unknown)`. Put option values under `options`")
            }
            let options: Context
            switch variant["options"] {
                case nil:
                    options = [:]
                case let dictionary as [String: Any]:
                    options = dictionary
                default:
                    throw VariantError(message: "`options` of variant `\(name)` must be a dictionary")
            }
            return Variant(name: name, description: variant["description"] as? String, options: options)
        }
    }
}
