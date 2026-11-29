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
        track: true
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

    func testResolverReceivesPromptAndResolvesConflicts() throws {
        let workDir = Path.temporary + "genesis-resolver-test-\(UUID().uuidString)"
        try workDir.mkpath()
        defer { try? workDir.delete() }

        let templatePath = workDir + "template.yml"
        func writeTemplate(_ value: String) throws {
            try templatePath.write("""
            name: ResolverTest
            track: true
            files:
              - path: out.txt
                contents: "\(value)"
            """)
        }
        let destination = workDir + "out"
        let cli = GenesisCLI()

        try writeTemplate("one")
        XCTAssertEqual(cli.run(arguments: ["generate", templatePath.string, "--destination", destination.string, "-n"]), 0)

        try (destination + "out.txt").write("local edit")
        try writeTemplate("two")
        let exit = cli.run(arguments: [
            "generate", templatePath.string,
            "--destination", destination.string,
            "-n",
            "--resolver", "cat > ../prompt.txt && echo \"$GENESIS_CONFLICT_REPORT\" > ../report-path.txt && printf 'resolved' > out.txt",
        ])
        XCTAssertEqual(exit, 0)

        let prompt: String = try (workDir + "prompt.txt").read()
        XCTAssertTrue(prompt.contains("- out.txt (user_edit, conflict_markers)"))
        XCTAssertTrue(prompt.contains(".genesis/conflicts/ResolverTest.json"))
        let reportPath: String = try (workDir + "report-path.txt").read()
        XCTAssertTrue(reportPath.hasSuffix(".genesis/conflicts/ResolverTest.json\n"))

        XCTAssertEqual(try (destination + "out.txt").read(), "resolved")
        // Everything resolved, so the report is cleaned up.
        XCTAssertFalse((destination + ".genesis/conflicts/ResolverTest.json").exists)
    }

    func testDiffExitCodesAndWritesNothing() throws {
        let workDir = Path.temporary + "genesis-diff-test-\(UUID().uuidString)"
        try workDir.mkpath()
        defer { try? workDir.delete() }

        let templatePath = workDir + "template.yml"
        func writeTemplate(_ value: String) throws {
            try templatePath.write("""
            name: DiffTest
            track: true
            files:
              - path: out.txt
                contents: "\(value)"
            """)
        }
        let destination = workDir + "out"
        let cli = GenesisCLI()
        let args = ["diff", templatePath.string, "--destination", destination.string, "-n"]

        try writeTemplate("one")
        XCTAssertEqual(cli.run(arguments: ["generate", templatePath.string, "--destination", destination.string, "-n"]), 0)
        XCTAssertEqual(cli.run(arguments: args), 0)
        XCTAssertEqual(cli.run(arguments: args + ["--template-only"]), 0)

        try writeTemplate("two")
        XCTAssertEqual(cli.run(arguments: args), 1)
        XCTAssertEqual(cli.run(arguments: args + ["--stat"]), 1)
        XCTAssertEqual(cli.run(arguments: args + ["--template-only"]), 1)
        XCTAssertEqual(try (destination + "out.txt").read(), "one")

        // A local edit with no template change isn't a template change.
        try writeTemplate("one")
        try (destination + "out.txt").write("local")
        XCTAssertEqual(cli.run(arguments: args + ["--template-only"]), 0)
    }

    func testTestCommandRunsEveryVariantAndReportsFailures() throws {
        let workDir = Path.temporary + "genesis-test-command-\(UUID().uuidString)"
        try workDir.mkpath()
        defer { try? workDir.delete() }

        let templatePath = workDir + "template.yml"
        try templatePath.write("""
        name: TestTemplate
        post_gen: echo post > post.txt
        verify: grep -q good out.txt
        options:
          - name: word
            required: true
          - name: extra
            type: boolean
            value: "true"
        files:
          - path: out.txt
            contents: "{{ word }}"
          - path: extra.txt
            contents: extra
            include: extra
        variants:
          full:
            description: Everything on
            options:
              word: good
          minimal:
            options:
              word: good
              extra: false
          broken:
            options:
              word: bad
        """)
        let destination = workDir + "out"
        // A fresh CLI per run: SwiftCLI keeps parsed values on the command.
        func run(_ arguments: [String]) -> Int32 { GenesisCLI().run(arguments: arguments) }
        let args = ["test", templatePath.string, "--destination", destination.string]

        // One failing variant fails the run, but every variant still runs.
        XCTAssertEqual(run(args), 1)
        XCTAssertEqual(try (destination + "full/out.txt").read(), "good")
        XCTAssertTrue((destination + "full/extra.txt").exists)
        XCTAssertEqual(try (destination + "full/post.txt").read(), "post\n")
        XCTAssertFalse((destination + "minimal/extra.txt").exists)
        XCTAssertEqual(try (destination + "broken/out.txt").read(), "bad")

        XCTAssertEqual(run(args + ["--variant", "full", "--variant", "minimal"]), 0)
        XCTAssertEqual(run(args + ["--variant", "broken", "--no-verify"]), 0)
        XCTAssertEqual(run(args + ["--variant", "missing"]), 1)

        // Each variant directory starts fresh.
        try (destination + "full/stale.txt").write("stale")
        XCTAssertEqual(run(args + ["--variant", "full"]), 0)
        XCTAssertFalse((destination + "full/stale.txt").exists)

        // Without --destination the output goes to a temporary directory.
        XCTAssertEqual(run(["test", templatePath.string, "--variant", "full"]), 0)
    }

    func testTestCommandFailsWithoutVariants() throws {
        let workDir = Path.temporary + "genesis-test-command-\(UUID().uuidString)"
        try workDir.mkpath()
        defer { try? workDir.delete() }

        let templatePath = workDir + "template.yml"
        try templatePath.write("""
        files:
          - path: out.txt
            contents: hello
        """)
        XCTAssertEqual(GenesisCLI().run(arguments: ["test", templatePath.string]), 1)
    }
}
