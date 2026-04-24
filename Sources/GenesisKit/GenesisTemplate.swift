import PathKit
import Yams

public struct GenesisTemplate: Equatable {
    public var section: TemplateSection
    public var path: Path

    public init(path: Path, section: TemplateSection) {
        self.path = path
        self.section = section
    }

    public init(path: Path) throws {
        let string: String = try path.read()
        try self.init(path: path, string: string)
    }

    public init(path: Path, string: String) throws {
        let decoder = YAMLDecoder()
        let section: TemplateSection = try decoder.decode(from: string)
        self.init(path: path, section: section)
    }
}

public struct TemplateSection: Equatable, Decodable {
    public var options: [Option]
    public var files: [File]
    public var verify: String?
    public var preGen: String?
    public var postGen: String?

    public init(
        files: [File] = [],
        options: [Option] = [],
        verify: String? = nil,
        preGen: String? = nil,
        postGen: String? = nil
    ) {
        self.files = files
        self.options = options
        self.verify = verify
        self.preGen = preGen
        self.postGen = postGen
    }

    enum CodingKeys: String, CodingKey {
        case options
        case files
        case verify
        case preGen = "pre_gen"
        case postGen = "post_gen"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        options = try container.decodeIfPresent([Option].self, forKey: .options) ?? []
        files = try container.decodeIfPresent([File].self, forKey: .files) ?? []
        verify = try container.decodeIfPresent(String.self, forKey: .verify)
        preGen = try container.decodeIfPresent(String.self, forKey: .preGen)
        postGen = try container.decodeIfPresent(String.self, forKey: .postGen)
    }
}
