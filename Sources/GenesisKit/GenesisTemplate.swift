import PathKit
import Yams

public struct GenesisTemplate: Equatable {
    public var name: String
    public var section: TemplateSection
    public var path: Path
    /// Named option sets from the manifest's `variants:` dictionary, in
    /// declaration order. Each is one test generation run by `genesis test`.
    public var variants: [Variant]

    public init(name: String, path: Path, section: TemplateSection, variants: [Variant] = []) {
        self.name = name
        self.path = path
        self.section = section
        self.variants = variants
    }

    public init(path: Path) throws {
        let string: String = try path.read()
        try self.init(path: path, string: string)
    }

    public init(path: Path, string: String) throws {
        let decoder = YAMLDecoder()
        let section: TemplateSection = try decoder.decode(from: string)
        let name = section.name?.nonEmpty ?? GenesisTemplate.defaultName(for: path)
        let variants = try Variant.variants(fromManifest: string)
        self.init(name: name, path: path, section: section, variants: variants)
    }

    /// Derives a stable name for a template when no explicit `name:` is set in
    /// its manifest. Uses the template file's parent directory name, which
    /// conventionally matches the template's identity (e.g. `SwiftApp/template.yml`
    /// → `"SwiftApp"`). Falls back to `"main"` when no usable parent component exists.
    static func defaultName(for path: Path) -> String {
        guard !path.string.isEmpty else { return "main" }
        let parentName = path.parent().lastComponent
        if parentName.isEmpty || parentName == "." || parentName == "/" {
            return "main"
        }
        return parentName
    }
}

private extension String {
    var nonEmpty: String? {
        return isEmpty ? nil : self
    }
}

public struct TemplateSection: Equatable, Decodable {
    public var name: String?
    public var options: [Option]
    public var files: [File]
    public var verify: String?
    public var preGen: String?
    public var postGen: String?
    /// Whether generations are tracked in `.genesis/` (manifest +
    /// base mirror) so later regenerations can merge and prune. Set it for
    /// project scaffolds; leave it off for templates that generate many
    /// independent components into one project. Defaults to false.
    public var track: Bool

    public init(
        name: String? = nil,
        files: [File] = [],
        options: [Option] = [],
        verify: String? = nil,
        preGen: String? = nil,
        postGen: String? = nil,
        track: Bool = false
    ) {
        self.name = name
        self.files = files
        self.options = options
        self.verify = verify
        self.preGen = preGen
        self.postGen = postGen
        self.track = track
    }

    enum CodingKeys: String, CodingKey {
        case name
        case options
        case files
        case verify
        case preGen = "pre_gen"
        case postGen = "post_gen"
        case track
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        options = try container.decodeIfPresent([Option].self, forKey: .options) ?? []
        files = try container.decodeIfPresent([File].self, forKey: .files) ?? []
        verify = try container.decodeIfPresent(String.self, forKey: .verify)
        preGen = try container.decodeIfPresent(String.self, forKey: .preGen)
        postGen = try container.decodeIfPresent(String.self, forKey: .postGen)
        track = try container.decodeIfPresent(Bool.self, forKey: .track) ?? false
    }
}
