import CommonCrypto
import Foundation
import PathKit

public struct Manifest {
    /// Version of genesis that wrote this manifest. Informational for now;
    /// future versions may use it to warn on "manifest written by newer binary"
    /// mismatches during regeneration.
    public var genesisVersion: String
    public var options: [String: Any]
    public var files: [FileEntry]

    public struct FileEntry: Codable, Comparable {
        public var path: String
        public var hash: String
        /// Which template entry produced the file (see `GeneratedFile.origin`),
        /// used to match renames. Absent in older manifests.
        public var origin: String?

        public init(path: String, hash: String, origin: String? = nil) {
            self.path = path
            self.hash = hash
            self.origin = origin
        }

        public static func < (lhs: FileEntry, rhs: FileEntry) -> Bool {
            return lhs.path < rhs.path
        }
    }

    public init(genesisVersion: String, options: [String: Any], files: [FileEntry]) {
        self.genesisVersion = genesisVersion
        self.options = options
        self.files = files.sorted()
    }

    public static func path(in destination: Path, templateName: String) -> Path {
        return destination + ".genesis/manifests/\(templateName).json"
    }

    public static func read(from path: Path) throws -> Manifest? {
        guard path.exists else { return nil }
        let data: Data = try path.read()
        return try JSONDecoder().decode(Manifest.self, from: data)
    }

    public func write(to path: Path) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try path.parent().mkpath()
        try path.write(data)
    }
}

extension Manifest: Codable {
    enum CodingKeys: String, CodingKey {
        case genesisVersion = "genesis_version"
        case options
        case files
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.genesisVersion = try container.decode(String.self, forKey: .genesisVersion)
        self.files = try container.decode([FileEntry].self, forKey: .files)
        let decoded = try container.decode([String: AnyCodable].self, forKey: .options)
        self.options = decoded.mapValues { $0.value }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(genesisVersion, forKey: .genesisVersion)
        try container.encode(files, forKey: .files)
        try container.encode(options.mapValues { AnyCodable($0) }, forKey: .options)
    }
}

enum Hasher {
    static func sha256(_ string: String) -> String {
        return sha256(Data(string.utf8))
    }

    static func sha256(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_SHA256(buffer.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(file path: Path) throws -> String {
        let data: Data = try path.read()
        return sha256(data)
    }
}

/// Type-erased codable wrapper so arbitrary option values (strings, numbers,
/// booleans, arrays, nested dictionaries) can round-trip through the manifest's
/// JSON options dictionary. Kept internal — callers see `[String: Any]`.
struct AnyCodable: Codable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            self.value = bool
        } else if let double = try? container.decode(Double.self) {
            // JSON doesn't distinguish `1` from `1.0`, so both round-trip to
            // whichever type we pick here. Prefer Int for values that fit
            // exactly — keeps the common integer case clean — and fall back
            // to Double for fractional values or Ints outside Int's range.
            if let int = Int(exactly: double) {
                self.value = int
            } else {
                self.value = double
            }
        } else if let string = try? container.decode(String.self) {
            self.value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            self.value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            self.value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "AnyCodable: unsupported type"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
            case is NSNull:
                try container.encodeNil()
            case let bool as Bool:
                try container.encode(bool)
            case let int as Int:
                try container.encode(int)
            case let double as Double:
                try container.encode(double)
            case let string as String:
                try container.encode(string)
            case let array as [Any]:
                try container.encode(array.map { AnyCodable($0) })
            case let dict as [String: Any]:
                try container.encode(dict.mapValues { AnyCodable($0) })
            default:
                let context = EncodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "AnyCodable: unsupported type \(type(of: value))"
                )
                throw EncodingError.invalidValue(value, context)
        }
    }
}
