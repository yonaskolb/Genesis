import GenesisKit
import PathKit
import XCTest

public class TemplateTests: XCTestCase {

    func testTemplateParsing() throws {
        let templateFixture = fixturePath + "template.yml"
        let parsedTemplate = try GenesisTemplate(path: templateFixture)

        let expectedFiles: [File] = [
            File(type: .template("Project.stencil"), path: "{{ project }}.swift"),
            File(type: .contents("File {{ name }} of type {{ type }}"), path: "{{ name }}.{{ type }}", include: "generate", context: "files"),
            File(type: .directory, path: "{{ path }}/Grandchild"),
            File(type: .contents("### Hello"), path: "README.md"),
            File(type: .copy("folder"), path: "folder"),
            File(type: .copy("folder2"), path: "new folder"),
        ]
        let expectedOptions: [Option] = [
            Option(name: "project", description: "The name of the project", value: "Project", type: .string, question: "What is the name of your project?", required: true),
            Option(name: "files", description: "The list of files", type: .array, question: "Do you wish to add a file?", options: [
                Option(name: "name", question: "What's the name of the file?"),
                Option(name: "type", type: .choice, question: "What sort of file?", choices: ["stencil", "swift"]),
                Option(name: "generate", value: "true", type: .boolean, question: "Should this be generated?"),
            ]),
            Option(name: "path", description: "The name of the path to App directory", value: "Parent/Child", type: .string, question: "What is the name of the path for App directory?", required: true),
            Option(name: "names", type: .array),
        ]
        let expectedTemplate = GenesisTemplate(
            name: "FixtureTemplate",
            path: templateFixture,
            section: TemplateSection(name: "FixtureTemplate", files: expectedFiles, options: expectedOptions)
        )

        XCTAssertEqual(expectedTemplate, parsedTemplate)
    }

    func testTemplateNameFallsBackToParentDir() throws {
        let yaml = """
        options:
          - name: foo
        """
        let template = try GenesisTemplate(path: "/tmp/MyTemplate/template.yml", string: yaml)
        XCTAssertEqual(template.name, "MyTemplate")
    }

    func testTemplateNameFallsBackToMainWhenNoParentDir() throws {
        let yaml = """
        options:
          - name: foo
        """
        let template = try GenesisTemplate(path: "template.yml", string: yaml)
        XCTAssertEqual(template.name, "main")
    }

    func testExplicitNameWinsOverFallback() throws {
        let yaml = """
        name: Explicit
        options:
          - name: foo
        """
        let template = try GenesisTemplate(path: "/tmp/ParentDir/template.yml", string: yaml)
        XCTAssertEqual(template.name, "Explicit")
    }

    func testVariantsParseInDeclarationOrder() throws {
        let yaml = """
        options:
          - name: name
        base: &base
          name: Example
        variants:
          zeta:
            description: Last alphabetically, first declared
            options:
              <<: *base
              enabled: true
              count: 2
              items: [a, b]
          alpha:
            options:
              <<: *base
              enabled: false
          empty: {}
        """
        let template = try GenesisTemplate(path: "Test/template.yml", string: yaml)

        XCTAssertEqual(template.variants.map { $0.name }, ["zeta", "alpha", "empty"])
        XCTAssertEqual(template.variants[0], Variant(
            name: "zeta",
            description: "Last alphabetically, first declared",
            options: ["name": "Example", "enabled": true, "count": 2, "items": ["a", "b"]]
        ))
        XCTAssertEqual(template.variants[1], Variant(name: "alpha", options: ["name": "Example", "enabled": false]))
        XCTAssertEqual(template.variants[2], Variant(name: "empty"))
    }

    func testTemplateWithoutVariants() throws {
        let template = try GenesisTemplate(path: "Test/template.yml", string: "files: []")
        XCTAssertEqual(template.variants, [])
    }

    func testVariantOptionsMustBeNested() {
        let yaml = """
        variants:
          full:
            name: Example
        """
        XCTAssertThrowsError(try GenesisTemplate(path: "Test/template.yml", string: yaml)) { error in
            XCTAssertEqual((error as? VariantError)?.message, "Variant `full` has unknown key `name`. Put option values under `options`")
        }
    }

    func testVariantsMustBeADictionary() {
        XCTAssertThrowsError(try GenesisTemplate(path: "Test/template.yml", string: "variants: [full]"))
    }
}
