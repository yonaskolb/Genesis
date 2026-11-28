@testable import GenesisKit
import struct GenesisKit.Option
import PathKit
@testable import SwiftCLI
import XCTest

public class GeneratorTests: XCTestCase {

    func expectGeneration(
        options: [Option] = [],
        files: [File] = [],
        context: Context = [:],
        expectedFiles: [GeneratedFile]? = nil,
        expectedContext: Context? = nil,
        expectedAnswers: [Answer]? = nil,
        inputs: [String]? = nil,
        askAll: Bool = false,
        file: StaticString = #file,
        line: UInt = #line
    ) throws {
        if let inputs = inputs {
            var inputIndex = -1
            Term.read = {
                inputIndex += 1
                return inputs[inputIndex]
            }
        }
        let template = GenesisTemplate(name: "test", path: "", section: TemplateSection(files: files, options: options))
        let generator = try TemplateGenerator(template: template)
        let generationResult = try generator.generate(context: context, interactive: inputs != nil, askAll: askAll)
        if let expectedFiles = expectedFiles {
            let generatedFiles = generationResult.files.sorted { $0.path < $1.path }
            let expectedFiles = expectedFiles.sorted { $0.path < $1.path }
            XCTAssertEqual(generatedFiles.count, expectedFiles.count, file: file, line: line)
            for (generatedFile, expectedFile) in zip(expectedFiles, generatedFiles) {
                XCTAssertEqual(
                    generatedFile,
                    expectedFile,
                    file: file,
                    line: line
                )
            }
        }
        if let expectedContext = expectedContext {
            XCTAssertTrue(NSDictionary(dictionary: expectedContext).isEqual(to: generationResult.context), "Context\n\(generationResult.context)\ndoes not equal\n\(expectedContext)", file: file, line: line)
        }
        if let expectedAnswers = expectedAnswers {
            XCTAssertEqual(generationResult.answers, expectedAnswers, file: file, line: line)
        }
    }

    func testOptionPassing() throws {
        let options = [Option(name: "name")]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift")]
        let expectedFiles = [GeneratedFile(path: "test.swift", contents: .file("name: test"))]
        try expectGeneration(options: options, files: files, context: ["name": "test"], expectedFiles: expectedFiles)
    }

    func testDefaultValues() throws {
        let options = [Option(name: "name", value: "test")]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift")]
        let expectedFiles = [GeneratedFile(path: "test.swift", contents: .file("name: test"))]
        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles)
    }

    func testFileInclude() throws {
        let options = [
            Option(name: "type"),
            Option(name: "includeFileC", type: .boolean),
            Option(name: "includeFileD", type: .boolean),
        ]
        let files = [
            File(type: .contents("a"), path: "a", include: "type == 'a'"),
            File(type: .contents("b"), path: "b", include: "type == 'b'"),
            File(type: .contents("c"), path: "c", include: "includeFileC"),
            File(type: .contents("d"), path: "d", include: "includeFileD"),
        ]
        let expectedFiles = [
            GeneratedFile(path: "a", contents: .file("a")),
            GeneratedFile(path: "c", contents: .file("c")),
        ]
        let context: Context = ["type": "a", "includeFileC": true, "includeFileD": false]
        try expectGeneration(options: options, files: files, context: context, expectedFiles: expectedFiles)
    }

    func testOptionInclude() throws {
        let options = [
            Option(name: "include_tests", type: .boolean),
            Option(name: "test_framework", type: .choice, required: true, choices: ["XCTest", "SwiftTesting"], include: "include_tests"),
        ]
        // excluded: not asked, not required, and a passed value is dropped
        try expectGeneration(
            options: options,
            context: ["include_tests": false, "test_framework": "XCTest"],
            expectedContext: ["include_tests": false]
        )
        // included: asked as normal
        try expectGeneration(
            options: options,
            context: ["include_tests": true],
            expectedContext: ["include_tests": true, "test_framework": "SwiftTesting"],
            inputs: ["2"]
        )
    }

    func testOptionIncludeSkipsQuestion() throws {
        let options = [
            Option(name: "include_tests", type: .boolean, question: "Tests?"),
            Option(name: "test_framework", question: "Framework?", include: "include_tests"),
        ]
        try expectGeneration(
            options: options,
            expectedContext: ["include_tests": false],
            expectedAnswers: [Answer(question: "Tests?", answer: Optional(false) as Any)],
            inputs: ["n"]
        )
    }

    func testDefaultValuesAreNotAskedByDefault() throws {
        let options = [Option(name: "name", value: "default", question: "Name?")]
        try expectGeneration(options: options, expectedContext: ["name": "default"], expectedAnswers: [], inputs: [])
    }

    func testBooleanDefaultValueIsABool() throws {
        let options = [Option(name: "demo", value: "false", type: .boolean)]
        let files = [File(type: .contents("demo"), path: "demo", include: "demo")]
        try expectGeneration(options: options, files: files, expectedFiles: [], expectedContext: ["demo": false])
        // passed in as a string, e.g. from env or --options
        try expectGeneration(options: [Option(name: "demo", type: .boolean)], files: files, context: ["demo": "false"], expectedFiles: [], expectedContext: ["demo": false])
    }

    func testAskAllOffersDefaultValues() throws {
        let options = [
            Option(name: "name", value: "app", question: "Name?"),
            Option(name: "cli", value: "{{ name }}-cli", question: "CLI?"),
            Option(name: "demo", value: "true", type: .boolean, question: "Demo?"),
            Option(name: "platform", value: "macOS", type: .choice, question: "Platform?", choices: ["iOS", "macOS"]),
        ]
        // empty answers accept the defaults, which can depend on earlier answers
        try expectGeneration(
            options: options,
            expectedContext: ["name": "app", "cli": "app-cli", "demo": true, "platform": "macOS"],
            inputs: ["", "", "", ""],
            askAll: true
        )
        try expectGeneration(
            options: options,
            expectedContext: ["name": "convo", "cli": "cnv", "demo": false, "platform": "iOS"],
            expectedAnswers: [
                Answer(question: "Name?", answer: Optional("convo") as Any),
                Answer(question: "CLI?", answer: Optional("cnv") as Any),
                Answer(question: "Demo?", answer: Optional(false) as Any),
                Answer(question: "Platform?", answer: Optional("iOS") as Any),
            ],
            inputs: ["convo", "cnv", "n", "1"],
            askAll: true
        )
    }

    func testAskForOption() throws {
        let options = [Option(name: "name", required: true)]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift")]
        let expectedFiles = [GeneratedFile(path: "test.swift", contents: .file("name: test"))]

        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles, inputs: ["test"])
    }

    func testAskForChoiceOption() throws {
        let options = [Option(name: "name", type: .choice, required: true, choices: ["one", "two"])]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift")]
        let expectedFiles = [GeneratedFile(path: "one.swift", contents: .file("name: one"))]

        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles, inputs: ["one"])
        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles, inputs: ["1"])
    }

    func testFailsOnMissingRequiredOption() throws {
        let options = [Option(name: "name", required: true)]

        let template = GenesisTemplate(name: "test", path: "", section: TemplateSection(files: [], options: options))
        let generator = try TemplateGenerator(template: template)
        XCTAssertThrowsError(try generator.generate(context: [:], interactive: false))
    }

    func testFailsOnMissingFiles() throws {
        let files = [File(type: .template("invalid"), path: "file")]

        let template = GenesisTemplate(name: "test", path: "", section: TemplateSection(files: files, options: []))
        let generator = try TemplateGenerator(template: template)
        XCTAssertThrowsError(try generator.generate(context: [:], interactive: false))
    }

    func testUsePassedOptionOverDefaultValues() throws {
        let options = [Option(name: "name", value: "default")]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift")]
        let expectedFiles = [GeneratedFile(path: "test.swift", contents: .file("name: test"))]
        try expectGeneration(options: options, files: files, context: ["name": "test"], expectedFiles: expectedFiles)
    }

    func testArrayOptions() throws {
        let options = [Option(name: "targets", type: .array, required: true)]
        let files = [
            File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift", context: "targets"),
            File(type: .contents("header"), path: "{{ name }}.h", include: "name == 'framework'", context: "targets"),
        ]
        let expectedFiles = [
            GeneratedFile(path: "app.swift", contents: .file("name: app")),
            GeneratedFile(path: "framework.swift", contents: .file("name: framework")),
            GeneratedFile(path: "framework.h", contents: .file("header")),
        ]
        let context: Context = ["targets": [["name": "app"], ["name": "framework"]]]
        try expectGeneration(options: options, files: files, context: context, expectedFiles: expectedFiles)
    }

    func testArrayOptionsInput() throws {
        let inputs = [
            "y",
            "app",
            "y",
            "framework",
            "n",
        ]
        let nameOption = Option(name: "name")
        let options = [Option(name: "targets", type: .array, required: true, options: [nameOption])]
        let files = [File(type: .contents("name: {{ name }}"), path: "{{ name }}.swift", context: "targets")]
        let expectedFiles = [
            GeneratedFile(path: "app.swift", contents: .file("name: app")),
            GeneratedFile(path: "framework.swift", contents: .file("name: framework")),
        ]
        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles, inputs: inputs)
    }

    func testReplaceQuestion() throws {
        let options = [
            Option(name: "name"),
            Option(name: "red", type: .boolean, question: "Should {{ name }} be red?"),
        ]
        let expectedAnswers = [Answer(question: "name", answer: Optional("wall") as Any), Answer(question: "Should wall be red?", answer: Optional(true) as Any)]
        try expectGeneration(options: options, files: [], context: [:], expectedAnswers: expectedAnswers, inputs: ["wall", "y"])
    }

    func testSetContext() throws {
        let options = [Option(name: "color", value: "red")]
        try expectGeneration(options: options, files: [], context: [:], expectedContext: ["color": "red"])
    }

    func testReplaceDefaultValue() throws {
        let options = [
            Option(name: "color", required: true),
            Option(name: "isRed", value: "{% if color == 'red' %}true{% endif %}"),
        ]
        try expectGeneration(options: options, files: [], context: [:], expectedContext: ["color": "red", "isRed": "true"], inputs: ["red"])
    }

    func testStencilFormatting() throws {

        let stencil = """

        {% if name %}
        let name = {{ name }}
        {% endif %}

        {% for color in colors %}
          - {{ color }}
        {% endfor %}

        """
        let expectedOutput = """

        let name = hello

          - red
          - blue

        """
        let context: Context = ["name": "hello", "colors": ["red", "blue"]]
        try expectGeneration(files: [File(type: .contents(stencil), path: "")], context: context, expectedFiles: [GeneratedFile(path: "", contents: .file(expectedOutput))])
    }

    func testGenerateDirectoryOnly() throws {
        let options = [Option(name: "path", value: "path/to", type: .string, required: true)]
        let files = [File(type: .directory, path: "{{ path }}/tests/")]
        let expectedFiles = [GeneratedFile(path: "path/to/tests/", contents: .directory)]

        try expectGeneration(options: options, files: files, context: [:], expectedFiles: expectedFiles)
    }

}
