@testable import GenesisKit
import struct GenesisKit.Option
import PathKit
import XCTest

public class WritingTests: XCTestCase {

    func testFixtureGeneration() throws {
        let template = try GenesisTemplate(path: fixturePath + "template.yml")
        let generator = try TemplateGenerator(template: template)
        let context: Context = [
            "project": "MyProject",
            "files":
                [
                    [
                        "name": "MyFile",
                        "type": "swift",
                        "generate": "true",
                    ]
                ],
            "path": "App/Child",
            "names": "Sarah, Stephen"
        ]
        let result = try generator.generate(context: context, interactive: false)
        try result.writeFiles(path: fixturePath + "generated", genesisVersion: "test")
    }

    func testManifestPrunesOrphans() throws {
        let destination = fixturePath + "manifest-prune"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "Sources/A.swift"),
            File(type: .contents("b"), path: "Sources/B.swift"),
        ]
        let firstTemplate = GenesisTemplate(name: "PruneTest", path: "", section: TemplateSection(files: firstFiles))
        let firstResult = try TemplateGenerator(template: firstTemplate).generate(context: [:], interactive: false)
        try firstResult.writeFiles(path: destination, genesisVersion: "test")

        XCTAssertTrue((destination + "Sources/A.swift").exists)
        XCTAssertTrue((destination + "Sources/B.swift").exists)
        XCTAssertTrue((destination + ".genesis/manifests/PruneTest.json").exists)

        let secondFiles = [File(type: .contents("a"), path: "Sources/A.swift")]
        let secondTemplate = GenesisTemplate(name: "PruneTest", path: "", section: TemplateSection(files: secondFiles))
        let secondResult = try TemplateGenerator(template: secondTemplate).generate(context: [:], interactive: false)
        let result = try secondResult.writeFiles(path: destination, genesisVersion: "test")

        XCTAssertTrue((destination + "Sources/A.swift").exists)
        XCTAssertFalse((destination + "Sources/B.swift").exists)
        XCTAssertEqual(result.removed.count, 1)
        XCTAssertEqual(result.unchanged.count, 1)
        XCTAssertTrue(result.keptOrphans.isEmpty)
    }

    func testManifestKeepsModifiedOrphans() throws {
        let destination = fixturePath + "manifest-modified"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        let firstTemplate = GenesisTemplate(name: "ModifiedTest", path: "", section: TemplateSection(files: firstFiles))
        let firstResult = try TemplateGenerator(template: firstTemplate).generate(context: [:], interactive: false)
        try firstResult.writeFiles(path: destination, genesisVersion: "test")

        try (destination + "B.swift").write("user edits")

        let secondFiles = [File(type: .contents("a"), path: "A.swift")]
        let secondTemplate = GenesisTemplate(name: "ModifiedTest", path: "", section: TemplateSection(files: secondFiles))
        let secondResult = try TemplateGenerator(template: secondTemplate).generate(context: [:], interactive: false)
        let result = try secondResult.writeFiles(path: destination, genesisVersion: "test", interactive: false)

        XCTAssertTrue((destination + "B.swift").exists)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertEqual(result.keptOrphans.count, 1)
    }

    func testManifestJSONFormat() throws {
        let destination = fixturePath + "manifest-format"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let files = [
            File(type: .contents("zzz"), path: "Zeta.swift"),
            File(type: .contents("aaa"), path: "Alpha.swift"),
            File(type: .contents("mmm"), path: "Middle.swift"),
        ]
        let template = GenesisTemplate(name: "FormatTest", path: "", section: TemplateSection(files: files))
        let result = try TemplateGenerator(template: template).generate(
            context: ["key_z": "z", "key_a": "a", "key_m": "m"],
            interactive: false
        )
        try result.writeFiles(path: destination, genesisVersion: "1.2.3")

        let manifestPath = destination + ".genesis/manifests/FormatTest.json"
        XCTAssertTrue(manifestPath.exists)
        let content: String = try manifestPath.read()

        // Pretty-printed = multiline with indentation.
        XCTAssertTrue(content.contains("\n"), "manifest should be multiline")
        XCTAssertTrue(content.contains("  "), "manifest should be indented")

        // Top-level keys sorted: files < genesis_version < options (alphabetical).
        guard
            let filesIdx = content.range(of: "\"files\"")?.lowerBound,
            let versionIdx = content.range(of: "\"genesis_version\"")?.lowerBound,
            let optionsIdx = content.range(of: "\"options\"")?.lowerBound
        else {
            return XCTFail("expected all three top-level keys")
        }
        XCTAssertLessThan(filesIdx, versionIdx)
        XCTAssertLessThan(versionIdx, optionsIdx)

        // Files array is sorted alphabetically by path.
        let alphaIdx = content.range(of: "Alpha.swift")!.lowerBound
        let middleIdx = content.range(of: "Middle.swift")!.lowerBound
        let zetaIdx = content.range(of: "Zeta.swift")!.lowerBound
        XCTAssertLessThan(alphaIdx, middleIdx)
        XCTAssertLessThan(middleIdx, zetaIdx)

        // Options object keys sorted (sortedKeys output applies recursively).
        let keyAIdx = content.range(of: "\"key_a\"")!.lowerBound
        let keyMIdx = content.range(of: "\"key_m\"")!.lowerBound
        let keyZIdx = content.range(of: "\"key_z\"")!.lowerBound
        XCTAssertLessThan(keyAIdx, keyMIdx)
        XCTAssertLessThan(keyMIdx, keyZIdx)
    }

    func testFirstGenerationWithoutManifest() throws {
        let destination = fixturePath + "first-gen"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let files = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        let template = GenesisTemplate(name: "FirstGen", path: "", section: TemplateSection(files: files))
        let result = try TemplateGenerator(template: template).generate(context: [:], interactive: false)
        let write = try result.writeFiles(path: destination, genesisVersion: "test")

        XCTAssertEqual(write.created.count, 2)
        XCTAssertTrue(write.removed.isEmpty)
        XCTAssertTrue(write.keptOrphans.isEmpty)
        XCTAssertTrue((destination + ".genesis/manifests/FirstGen.json").exists)
    }

    func testPrunesEmptyParentDirectories() throws {
        let destination = fixturePath + "empty-parent-prune"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("root"), path: "Root.swift"),
            File(type: .contents("nested"), path: "Sources/Deep/Nested.swift"),
        ]
        let firstTemplate = GenesisTemplate(name: "EmptyParent", path: "", section: TemplateSection(files: firstFiles))
        try TemplateGenerator(template: firstTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertTrue((destination + "Sources/Deep/Nested.swift").exists)

        let secondFiles = [File(type: .contents("root"), path: "Root.swift")]
        let secondTemplate = GenesisTemplate(name: "EmptyParent", path: "", section: TemplateSection(files: secondFiles))
        try TemplateGenerator(template: secondTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertFalse((destination + "Sources/Deep/Nested.swift").exists)
        XCTAssertFalse((destination + "Sources/Deep").exists, "empty Deep/ should be pruned")
        XCTAssertFalse((destination + "Sources").exists, "empty Sources/ should be pruned")
        XCTAssertTrue((destination + "Root.swift").exists)
    }

    func testMultipleTemplatesInSameDestination() throws {
        let destination = fixturePath + "multi-template"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let templateA = GenesisTemplate(
            name: "TemplateA",
            path: "",
            section: TemplateSection(files: [
                File(type: .contents("a1"), path: "A1.swift"),
                File(type: .contents("a2"), path: "A2.swift"),
            ])
        )
        let templateB = GenesisTemplate(
            name: "TemplateB",
            path: "",
            section: TemplateSection(files: [
                File(type: .contents("b1"), path: "B1.swift"),
            ])
        )

        try TemplateGenerator(template: templateA)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")
        try TemplateGenerator(template: templateB)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertTrue((destination + ".genesis/manifests/TemplateA.json").exists)
        XCTAssertTrue((destination + ".genesis/manifests/TemplateB.json").exists)
        XCTAssertTrue((destination + "A1.swift").exists)
        XCTAssertTrue((destination + "B1.swift").exists)

        // Regenerate A with a smaller file list; B's files must not be considered orphans.
        let smallerA = GenesisTemplate(
            name: "TemplateA",
            path: "",
            section: TemplateSection(files: [File(type: .contents("a1"), path: "A1.swift")])
        )
        let result = try TemplateGenerator(template: smallerA)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertFalse((destination + "A2.swift").exists, "A's orphan should be removed")
        XCTAssertTrue((destination + "B1.swift").exists, "B's file must survive")
        XCTAssertEqual(result.removed.count, 1)
        XCTAssertFalse(result.removed.contains { $0.path.string == "B1.swift" })
    }

    func testCopyDirectoryStates() throws {
        let destination = fixturePath + "copy-dir-states"
        let sourceDir = fixturePath + "copy-dir-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "one.txt").write("one")
        try (sourceDir + "two.txt").write("two")

        let template = GenesisTemplate(
            name: "CopyDirStates",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        let firstWrite = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")
        XCTAssertEqual(firstWrite.created.count, 2)
        XCTAssertTrue(firstWrite.unchanged.isEmpty)

        // Second run, source unchanged → all files should be unchanged.
        let secondWrite = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")
        XCTAssertEqual(secondWrite.unchanged.count, 2)
        XCTAssertTrue(secondWrite.modified.isEmpty)
        XCTAssertTrue(secondWrite.created.isEmpty)

        // Modify one source file → one modified, one unchanged.
        try (sourceDir + "one.txt").write("one-updated")
        let thirdWrite = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")
        XCTAssertEqual(thirdWrite.modified.count, 1)
        XCTAssertEqual(thirdWrite.unchanged.count, 1)
    }

    func testDescriptionOutput() throws {
        let empty = WriteResult(files: [])
        XCTAssertEqual(empty.description, "")
        XCTAssertEqual(empty.changedDescription(), "")
        XCTAssertFalse(empty.hasChanged)

        let mixed = WriteResult(files: [
            FileResult(path: "A.swift", state: .created),
            FileResult(path: "B.swift", state: .created),
            FileResult(path: "C.swift", state: .modified),
            FileResult(path: "D.swift", state: .unchanged),
            FileResult(path: "E.swift", state: .removed),
            FileResult(path: "F.swift", state: .keptOrphan),
        ])
        XCTAssertEqual(mixed.description, "2 created, 1 modified, 1 unchanged, 1 removed, 1 kept orphans")
        XCTAssertTrue(mixed.hasChanged)

        let changed = mixed.changedDescription()
        XCTAssertTrue(changed.contains("Created:"))
        XCTAssertTrue(changed.contains("A.swift"))
        XCTAssertTrue(changed.contains("Modified:"))
        XCTAssertTrue(changed.contains("Removed:"))
        XCTAssertTrue(changed.contains("Kept locally modified orphans"))
        XCTAssertFalse(changed.contains("Unchanged:"), "unchanged files shouldn't appear in change summary")

        let allUnchanged = WriteResult(files: [
            FileResult(path: "A.swift", state: .unchanged),
        ])
        XCTAssertFalse(allUnchanged.hasChanged)
    }

    func testMissingOrphanIsSkippedSilently() throws {
        let destination = fixturePath + "missing-orphan"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        let firstTemplate = GenesisTemplate(name: "MissingOrphan", path: "", section: TemplateSection(files: firstFiles))
        try TemplateGenerator(template: firstTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        // User deletes B.swift manually.
        try (destination + "B.swift").delete()

        let secondFiles = [File(type: .contents("a"), path: "A.swift")]
        let secondTemplate = GenesisTemplate(name: "MissingOrphan", path: "", section: TemplateSection(files: secondFiles))
        let result = try TemplateGenerator(template: secondTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        // File was already gone — nothing to delete, no error, no keptOrphan.
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertTrue(result.keptOrphans.isEmpty)
        XCTAssertEqual(result.unchanged.count, 1)
    }

    func testAnyCodableRoundTrip() throws {
        let destination = fixturePath + "anycodable-roundtrip"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let context: Context = [
            "a_string": "hello",
            "a_bool": true,
            "an_int": 42,
            "a_whole_double": 3.0,
            "a_fractional_double": 3.14,
            "an_array": ["x", "y", "z"],
            "a_nested": ["inner_key": "inner_value", "inner_flag": false] as [String: Any],
        ]
        let template = GenesisTemplate(
            name: "RoundTrip",
            path: "",
            section: TemplateSection(files: [File(type: .contents("x"), path: "X.swift")])
        )
        try TemplateGenerator(template: template)
            .generate(context: context, interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        let manifestPath = destination + ".genesis/manifests/RoundTrip.json"
        let manifest = try Manifest.read(from: manifestPath)
        XCTAssertNotNil(manifest)

        XCTAssertEqual(manifest?.options["a_string"] as? String, "hello")
        XCTAssertEqual(manifest?.options["a_bool"] as? Bool, true)
        XCTAssertEqual(manifest?.options["an_int"] as? Int, 42)
        // Whole Doubles are indistinguishable from Ints in JSON, so they narrow
        // to Int. Fractional values stay as Double.
        XCTAssertEqual(manifest?.options["a_whole_double"] as? Int, 3)
        XCTAssertEqual(manifest?.options["a_fractional_double"] as? Double, 3.14)
        XCTAssertEqual(manifest?.options["an_array"] as? [String], ["x", "y", "z"])
        if let nested = manifest?.options["a_nested"] as? [String: Any] {
            XCTAssertEqual(nested["inner_key"] as? String, "inner_value")
            XCTAssertEqual(nested["inner_flag"] as? Bool, false)
        } else {
            XCTFail("nested dict did not round-trip")
        }
    }

    func testWriteResultStates() throws {
        let destination = fixturePath + "writeresult-states"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        let template1 = GenesisTemplate(name: "StatesTest", path: "", section: TemplateSection(files: firstFiles))
        let result1 = try TemplateGenerator(template: template1).generate(context: [:], interactive: false)
        let write1 = try result1.writeFiles(path: destination, genesisVersion: "test")
        XCTAssertEqual(write1.created.count, 2)
        XCTAssertTrue(write1.modified.isEmpty)
        XCTAssertTrue(write1.unchanged.isEmpty)

        let secondFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b-updated"), path: "B.swift"),
            File(type: .contents("c"), path: "C.swift"),
        ]
        let template2 = GenesisTemplate(name: "StatesTest", path: "", section: TemplateSection(files: secondFiles))
        let result2 = try TemplateGenerator(template: template2).generate(context: [:], interactive: false)
        let write2 = try result2.writeFiles(path: destination, genesisVersion: "test")
        XCTAssertEqual(write2.unchanged.count, 1)
        XCTAssertEqual(write2.modified.count, 1)
        XCTAssertEqual(write2.created.count, 1)
        XCTAssertTrue(write2.hasChanged)
    }

    /// A crashed/killed previous run might leave a `.{name}.genesis-tmp`
    /// sibling next to a copy destination. The next run must clear that stale
    /// temp before staging the new copy — otherwise `source.copy(tempPath)`
    /// would fail with "file exists."
    func testStaleTempIsCleanedUpDuringCopy() throws {
        let destination = fixturePath + "stale-temp"
        let sourceDir = fixturePath + "stale-temp-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "one.txt").write("one")

        try destination.mkpath()
        // Simulate leftover staging path from a prior crashed run.
        let staleTemp = destination + ".copied.genesis-tmp"
        try staleTemp.write("garbage from previous run")

        let template = GenesisTemplate(
            name: "StaleTemp",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertFalse(staleTemp.exists, "stale temp should be cleaned up")
        XCTAssertTrue((destination + "copied/one.txt").exists)
        XCTAssertEqual(result.created.count, 1)
    }

    /// If `source.copy(tempPath)` fails, the destination tree must still be
    /// intact — unlike the old delete-then-copy order which left the user
    /// with nothing when a copy went sideways.
    func testCopyDestinationSurvivesIfSourceVanishes() throws {
        let destination = fixturePath + "copy-rollback"
        let sourceDir = fixturePath + "copy-rollback-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "one.txt").write("original")

        let template = GenesisTemplate(
            name: "CopyRollback",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test")

        XCTAssertTrue((destination + "copied/one.txt").exists)

        // Simulate the source disappearing between generate() and writeFiles() —
        // e.g. a concurrent cleanup, network FS flake, or author error.
        try sourceDir.delete()

        let secondGen = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
        XCTAssertThrowsError(try secondGen.writeFiles(path: destination, genesisVersion: "test"))

        // Destination tree must survive the failed regen.
        XCTAssertTrue((destination + "copied").exists, "destination must not be destroyed on copy failure")
        XCTAssertTrue((destination + "copied/one.txt").exists, "original file must survive")
        let content: String = try (destination + "copied/one.txt").read()
        XCTAssertEqual(content, "original")
    }
}
