import Foundation
@testable import GenesisCLI
@testable import GenesisKit
import PathKit
import SwiftCLI
import XCTest

public class CLITests: XCTestCase {

    func testCLI() {
        let cli = GenesisCLI()
        XCTAssertEqual(cli.run(arguments: [""]), 1)
        XCTAssertEqual(cli.run(arguments: ["invalid"]), 1)
        XCTAssertEqual(cli.run(arguments: ["help"]), 0)
    }

    func testOptionsParserParsesSingleScalarOption() throws {
        let context = try CommandLineOptionsParser.parse("name: Foo")

        XCTAssertEqual(context["name"] as? String, "Foo")
    }

    func testOptionsParserParsesMultipleScalarOptions() throws {
        let context = try CommandLineOptionsParser.parse("name: Foo, enabled: true")

        XCTAssertEqual(context["name"] as? String, "Foo")
        XCTAssertEqual(context["enabled"] as? String, "true")
    }

    func testOptionsParserParsesBracketArrayOption() throws {
        let context = try CommandLineOptionsParser.parse("actions: [tap, refresh, dismiss]")

        XCTAssertEqual(context["actions"] as? [String], ["tap", "refresh", "dismiss"])
    }

    func testOptionsParserPreservesColonInValue() throws {
        let context = try CommandLineOptionsParser.parse("url: https://example.com/path:segment, name: Foo")

        XCTAssertEqual(context["url"] as? String, "https://example.com/path:segment")
        XCTAssertEqual(context["name"] as? String, "Foo")
    }

    func testOptionsParserPreservesEscapedCommaInValue() throws {
        let context = try CommandLineOptionsParser.parse("title: Hello\\, world, name: Foo")

        XCTAssertEqual(context["title"] as? String, "Hello, world")
        XCTAssertEqual(context["name"] as? String, "Foo")
    }

    func testOptionsParserThrowsForMalformedEntry() {
        XCTAssertThrowsError(try CommandLineOptionsParser.parse("name: Foo, malformed")) { error in
            XCTAssertEqual(error as? CommandLineOptionsParserError, .malformedOption("malformed"))
        }
    }

    func testOptionsParserThrowsForDuplicateKey() {
        XCTAssertThrowsError(try CommandLineOptionsParser.parse("actions: tap, actions: refresh")) { error in
            XCTAssertEqual(error as? CommandLineOptionsParserError, .duplicateKey("actions"))
        }
    }

    func testEnvVarsNotMatchingDeclaredOptionsDoNotLeakToManifest() throws {
        let workDir = Path.temporary + "genesis-env-filter-test-\(UUID().uuidString)"
        try workDir.mkpath()
        defer { try? workDir.delete() }

        let templatePath = workDir + "template.yml"
        try templatePath.write("""
        name: EnvFilterTest
        options:
          - name: GENESIS_TEST_DECLARED
            type: string
        files:
          - path: out.txt
            contents: "{{ GENESIS_TEST_DECLARED }}"
        """)
        let destination = workDir + "out"

        setenv("GENESIS_TEST_DECLARED", "declared-value", 1)
        setenv("GENESIS_TEST_SECRET_DO_NOT_LEAK", "super-secret-token", 1)
        defer {
            unsetenv("GENESIS_TEST_DECLARED")
            unsetenv("GENESIS_TEST_SECRET_DO_NOT_LEAK")
        }

        let cli = GenesisCLI()
        let exit = cli.run(arguments: [
            "generate", templatePath.string,
            "--destination", destination.string,
            "-n",
        ])
        XCTAssertEqual(exit, 0)

        let manifestPath = destination + ".genesis/manifests/EnvFilterTest.json"
        let manifest = try Manifest.read(from: manifestPath)
        XCTAssertNotNil(manifest)
        XCTAssertEqual(manifest?.options["GENESIS_TEST_DECLARED"] as? String, "declared-value")
        XCTAssertNil(manifest?.options["GENESIS_TEST_SECRET_DO_NOT_LEAK"])
        // Sanity check: typical shell env vars that shouldn't leak.
        XCTAssertNil(manifest?.options["PATH"])
        XCTAssertNil(manifest?.options["HOME"])
    }
}
