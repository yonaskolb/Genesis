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
        try result.writeFiles(path: fixturePath + "generated", genesisVersion: "test", track: true)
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
        try firstResult.writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertTrue((destination + "Sources/A.swift").exists)
        XCTAssertTrue((destination + "Sources/B.swift").exists)
        XCTAssertTrue((destination + ".genesis/manifests/PruneTest.json").exists)

        let secondFiles = [File(type: .contents("a"), path: "Sources/A.swift")]
        let secondTemplate = GenesisTemplate(name: "PruneTest", path: "", section: TemplateSection(files: secondFiles))
        let secondResult = try TemplateGenerator(template: secondTemplate).generate(context: [:], interactive: false)
        let result = try secondResult.writeFiles(path: destination, genesisVersion: "test", track: true)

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
        try firstResult.writeFiles(path: destination, genesisVersion: "test", track: true)

        try (destination + "B.swift").write("user edits")

        let secondFiles = [File(type: .contents("a"), path: "A.swift")]
        let secondTemplate = GenesisTemplate(name: "ModifiedTest", path: "", section: TemplateSection(files: secondFiles))
        let secondResult = try TemplateGenerator(template: secondTemplate).generate(context: [:], interactive: false)
        let result = try secondResult.writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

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
        try result.writeFiles(path: destination, genesisVersion: "1.2.3", track: true)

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
        let write = try result.writeFiles(path: destination, genesisVersion: "test", track: true)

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertTrue((destination + "Sources/Deep/Nested.swift").exists)

        let secondFiles = [File(type: .contents("root"), path: "Root.swift")]
        let secondTemplate = GenesisTemplate(name: "EmptyParent", path: "", section: TemplateSection(files: secondFiles))
        try TemplateGenerator(template: secondTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)
        try TemplateGenerator(template: templateB)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)
        XCTAssertEqual(firstWrite.created.count, 2)
        XCTAssertTrue(firstWrite.unchanged.isEmpty)

        // Second run, source unchanged → all files should be unchanged.
        let secondWrite = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)
        XCTAssertEqual(secondWrite.unchanged.count, 2)
        XCTAssertTrue(secondWrite.modified.isEmpty)
        XCTAssertTrue(secondWrite.created.isEmpty)

        // Modify one source file → one modified, one unchanged.
        try (sourceDir + "one.txt").write("one-updated")
        let thirdWrite = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)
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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User deletes B.swift manually.
        try (destination + "B.swift").delete()

        let secondFiles = [File(type: .contents("a"), path: "A.swift")]
        let secondTemplate = GenesisTemplate(name: "MissingOrphan", path: "", section: TemplateSection(files: secondFiles))
        let result = try TemplateGenerator(template: secondTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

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
        let write1 = try result1.writeFiles(path: destination, genesisVersion: "test", track: true)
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
        let write2 = try result2.writeFiles(path: destination, genesisVersion: "test", track: true)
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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertFalse(staleTemp.exists, "stale temp should be cleaned up")
        XCTAssertTrue((destination + "copied/one.txt").exists)
        XCTAssertEqual(result.created.count, 1)
    }

    /// First generation into a destination that already has unrelated files
    /// must not touch them, and must not surface them as orphans or kept
    /// orphans — there's no manifest yet, so there's nothing to compare against.
    /// Regression guard: without this test, someone could reintroduce an
    /// "orphan scan of everything on disk" and silently delete user files.
    func testFirstGenerationIgnoresPreExistingFiles() throws {
        let destination = fixturePath + "first-gen-preexisting"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        try destination.mkpath()
        try (destination + "user-file.txt").write("user content")
        try (destination + "nested").mkpath()
        try (destination + "nested/another.txt").write("more user content")

        let files = [File(type: .contents("generated"), path: "Generated.swift")]
        let template = GenesisTemplate(name: "FirstGenPreexisting", path: "", section: TemplateSection(files: files))
        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertEqual(result.created.count, 1)
        XCTAssertTrue(result.keptOrphans.isEmpty, "no manifest means no orphan scan")
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertFalse(result.description.contains("kept orphans"), "description must not mention kept orphans when there are none")
        XCTAssertFalse(result.changedDescription().contains("Kept locally modified orphans"))

        // User's pre-existing files must survive untouched.
        XCTAssertTrue((destination + "user-file.txt").exists)
        let preserved: String = try (destination + "user-file.txt").read()
        XCTAssertEqual(preserved, "user content")
        XCTAssertTrue((destination + "nested/another.txt").exists)
    }

    /// `.genesis/manifests/{name}.json` must survive an orphan pass even if
    /// that pass would have otherwise pruned the `.genesis/` directory via
    /// empty-parent cleanup. The manifest is written after pruning precisely
    /// so this can't regress, but the explicit skip in pruneEmptyParents is
    /// the real safety net — this test exercises it.
    func testGenesisDirectoryIsNeverPruned() throws {
        let destination = fixturePath + "genesis-dir-survives"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        // First gen: produce a single deeply-nested file whose pruning would
        // walk up past `.genesis/` if the skip weren't in place.
        let firstFiles = [File(type: .contents("only"), path: "deep/nested/Only.swift")]
        let firstTemplate = GenesisTemplate(name: "GenesisDir", path: "", section: TemplateSection(files: firstFiles))
        try TemplateGenerator(template: firstTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertTrue((destination + ".genesis/manifests/GenesisDir.json").exists)

        // Second gen: produce zero files so the old one becomes an orphan,
        // gets pruned, and the empty-parent walk climbs up the tree.
        let secondTemplate = GenesisTemplate(name: "GenesisDir", path: "", section: TemplateSection(files: []))
        try TemplateGenerator(template: secondTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertFalse((destination + "deep").exists, "orphan's empty parents should be pruned")
        XCTAssertTrue((destination + ".genesis/manifests/GenesisDir.json").exists, ".genesis must survive")
    }

    /// Flipping `include:` from true to false on a regen removes the file
    /// from the new output, which should make the previously-generated copy
    /// an orphan — and get deleted since its hash matches.
    func testIncludeConditionalProducesOrphan() throws {
        let destination = fixturePath + "include-orphan"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let files = [
            File(type: .contents("always"), path: "Always.swift"),
            File(type: .contents("optional"), path: "Optional.swift", include: "include_optional"),
        ]
        let template = GenesisTemplate(name: "IncludeOrphan", path: "", section: TemplateSection(files: files))

        try TemplateGenerator(template: template)
            .generate(context: ["include_optional": true], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)
        XCTAssertTrue((destination + "Optional.swift").exists)

        let result = try TemplateGenerator(template: template)
            .generate(context: ["include_optional": false], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertFalse((destination + "Optional.swift").exists, "excluded file should become an orphan and get pruned")
        XCTAssertEqual(result.removed.count, 1)
        XCTAssertEqual(result.removed.first?.path.string, "Optional.swift")
    }

    /// The genesis version string passed to writeFiles must round-trip through
    /// the manifest so future binaries can detect cross-version regenerations.
    func testManifestPreservesGenesisVersion() throws {
        let destination = fixturePath + "manifest-version"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let template = GenesisTemplate(
            name: "VersionTest",
            path: "",
            section: TemplateSection(files: [File(type: .contents("x"), path: "X.swift")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "4.2.1", track: true)

        let manifest = try Manifest.read(from: destination + ".genesis/manifests/VersionTest.json")
        XCTAssertEqual(manifest?.genesisVersion, "4.2.1")
    }

    /// Running the same template twice with the same context must be
    /// idempotent — every file is `.unchanged` and no orphans appear.
    func testRegenerationIsIdempotent() throws {
        let destination = fixturePath + "idempotent"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let files = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "Nested/B.swift"),
        ]
        let template = GenesisTemplate(name: "Idempotent", path: "", section: TemplateSection(files: files))

        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)
        let second = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertEqual(second.unchanged.count, 2)
        XCTAssertTrue(second.created.isEmpty)
        XCTAssertTrue(second.modified.isEmpty)
        XCTAssertTrue(second.removed.isEmpty)
        XCTAssertTrue(second.keptOrphans.isEmpty)
        XCTAssertFalse(second.hasChanged)
    }

    /// Orphan pruning must survive multiple regeneration cycles — files added
    /// in cycle N must be tracked and become candidates for pruning in cycle N+1.
    func testOrphanPruningAcrossMultipleCycles() throws {
        let destination = fixturePath + "prune-cycles"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        func gen(_ paths: [String]) throws -> WriteResult {
            let files = paths.map { File(type: .contents($0), path: $0) }
            let template = GenesisTemplate(name: "Cycles", path: "", section: TemplateSection(files: files))
            return try TemplateGenerator(template: template)
                .generate(context: [:], interactive: false)
                .writeFiles(path: destination, genesisVersion: "test", track: true)
        }

        // Cycle 1: A, B
        _ = try gen(["A.swift", "B.swift"])
        XCTAssertTrue((destination + "A.swift").exists)
        XCTAssertTrue((destination + "B.swift").exists)

        // Cycle 2: A only → B becomes orphan and is removed.
        let cycle2 = try gen(["A.swift"])
        XCTAssertFalse((destination + "B.swift").exists)
        XCTAssertEqual(cycle2.removed.count, 1)

        // Cycle 3: A, C → C is new, A unchanged, nothing to prune.
        let cycle3 = try gen(["A.swift", "C.swift"])
        XCTAssertTrue((destination + "C.swift").exists)
        XCTAssertEqual(cycle3.created.count, 1)
        XCTAssertEqual(cycle3.unchanged.count, 1)
        XCTAssertTrue(cycle3.removed.isEmpty)

        // Cycle 4: empty → both A and C should be pruned.
        let cycle4 = try gen([])
        XCTAssertFalse((destination + "A.swift").exists)
        XCTAssertFalse((destination + "C.swift").exists)
        XCTAssertEqual(cycle4.removed.count, 2)
    }

    /// Context values declared at generation time must round-trip through the
    /// manifest so a regeneration tool can read them back and re-render with
    /// the same inputs.
    func testManifestPersistsContextOptions() throws {
        let destination = fixturePath + "manifest-options"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let context: Context = [
            "project": "Acme",
            "flag": true,
            "count": 7,
        ]
        let template = GenesisTemplate(
            name: "OptionsPersist",
            path: "",
            section: TemplateSection(files: [File(type: .contents("x"), path: "X.swift")])
        )
        try TemplateGenerator(template: template)
            .generate(context: context, interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        let manifest = try Manifest.read(from: destination + ".genesis/manifests/OptionsPersist.json")
        XCTAssertEqual(manifest?.options["project"] as? String, "Acme")
        XCTAssertEqual(manifest?.options["flag"] as? Bool, true)
        XCTAssertEqual(manifest?.options["count"] as? Int, 7)
    }

    /// Files the user added inside a managed copy directory must survive
    /// regeneration — they're neither in the source nor in the manifest, so
    /// we should leave them alone and not mention them in the WriteResult.
    func testCopyDirectoryPreservesUserAddedFiles() throws {
        let destination = fixturePath + "copy-user-added"
        let sourceDir = fixturePath + "copy-user-added-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "template.txt").write("template")

        let template = GenesisTemplate(
            name: "CopyUserAdded",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )

        // First run: lays down template.txt and a manifest.
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User drops their own file alongside the template's content.
        let userFile = destination + "copied/user-notes.md"
        try userFile.write("my notes")
        // And a nested user file, too.
        let nestedUserFile = destination + "copied/user-dir/deep.txt"
        try nestedUserFile.parent().mkpath()
        try nestedUserFile.write("deep notes")

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // Template file stays unchanged, user files survive untouched.
        XCTAssertTrue((destination + "copied/template.txt").exists)
        XCTAssertTrue(userFile.exists)
        XCTAssertTrue(nestedUserFile.exists)
        let userContent: String = try userFile.read()
        XCTAssertEqual(userContent, "my notes")
        let nestedContent: String = try nestedUserFile.read()
        XCTAssertEqual(nestedContent, "deep notes")

        // WriteResult should not reference either user file.
        let paths = Set(result.files.map { $0.path.string })
        XCTAssertFalse(paths.contains("copied/user-notes.md"))
        XCTAssertFalse(paths.contains("copied/user-dir/deep.txt"))
    }

    /// Regression guard for the old wholesale delete+swap: a user edit inside
    /// a copy directory used to be clobbered silently. Now it should be kept
    /// as an orphan in non-interactive mode (matching top-level orphan flow).
    func testCopyDirectoryKeepsUserEditedFileNonInteractive() throws {
        let destination = fixturePath + "copy-user-edit"
        let sourceDir = fixturePath + "copy-user-edit-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "one.txt").write("original")
        try (sourceDir + "two.txt").write("two")

        let template = GenesisTemplate(
            name: "CopyUserEdit",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )

        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User edits one of the copy's files.
        try (destination + "copied/one.txt").write("USER EDIT")

        // Bump the source so we'd otherwise have a reason to rewrite one.txt.
        try (sourceDir + "one.txt").write("updated source")

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

        // User's edit survived; the template didn't clobber it.
        let oneContents: String = try (destination + "copied/one.txt").read()
        XCTAssertEqual(oneContents, "USER EDIT", "user edit must not be overwritten in non-interactive mode")

        XCTAssertEqual(result.skipped.count, 1)
        XCTAssertEqual(result.skipped.first?.path.string, "copied/one.txt")

        // two.txt wasn't edited and source didn't change → unchanged.
        XCTAssertTrue(result.unchanged.contains { $0.path.string == "copied/two.txt" })
    }

    /// Changing a source file that the user hasn't touched should produce
    /// `.modified` (template still owns it — safe to overwrite).
    func testCopyDirectoryReportsModifiedForSourceChange() throws {
        let destination = fixturePath + "copy-source-change"
        let sourceDir = fixturePath + "copy-source-change-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "a.txt").write("v1")

        let template = GenesisTemplate(
            name: "CopySourceChange",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        try (sourceDir + "a.txt").write("v2")

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertEqual(result.modified.count, 1)
        let written: String = try (destination + "copied/a.txt").read()
        XCTAssertEqual(written, "v2")
    }

    /// Files removed from the source between regenerations should flow through
    /// the top-level orphan pass: if the user hasn't touched the old file, it
    /// gets pruned; if they have, it's kept.
    func testCopyDirectorySourceRemovalPrunesCleanFile() throws {
        let destination = fixturePath + "copy-source-remove"
        let sourceDir = fixturePath + "copy-source-remove-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "keep.txt").write("keep")
        try (sourceDir + "drop.txt").write("drop")

        let template = GenesisTemplate(
            name: "CopySourceRemoval",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // Remove drop.txt from the source.
        try (sourceDir + "drop.txt").delete()

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertFalse((destination + "copied/drop.txt").exists, "source-removed file should be pruned")
        XCTAssertTrue((destination + "copied/keep.txt").exists)
        XCTAssertEqual(result.removed.count, 1)
        XCTAssertEqual(result.removed.first?.path.string, "copied/drop.txt")
        XCTAssertTrue(result.keptOrphans.isEmpty)
    }

    /// Edge case of the above: if the user edited the file that the source
    /// then removes, the orphan pass should keep it.
    func testCopyDirectorySourceRemovalKeepsEditedFile() throws {
        let destination = fixturePath + "copy-source-remove-edited"
        let sourceDir = fixturePath + "copy-source-remove-edited-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "x.txt").write("original")

        let template = GenesisTemplate(
            name: "CopyEditedOrphan",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User edits, then source removes the file entirely.
        try (destination + "copied/x.txt").write("MY EDITS")
        try (sourceDir + "x.txt").delete()

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

        XCTAssertTrue((destination + "copied/x.txt").exists, "user-edited orphan must be kept")
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertEqual(result.keptOrphans.count, 1)
        let surviving: String = try (destination + "copied/x.txt").read()
        XCTAssertEqual(surviving, "MY EDITS")
    }

    /// First generation into a destination where a user has already placed a
    /// file at a path that the source will also produce: there's no manifest
    /// to consult, so treat it as a collision and keep the user's file in
    /// non-interactive mode.
    func testCopyDirectoryCollisionWithoutManifest() throws {
        let destination = fixturePath + "copy-collision"
        let sourceDir = fixturePath + "copy-collision-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "shared.txt").write("from source")

        // User had already created a file at the colliding path.
        try (destination + "copied").mkpath()
        try (destination + "copied/shared.txt").write("user pre-existing")

        let template = GenesisTemplate(
            name: "CopyCollision",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

        let surviving: String = try (destination + "copied/shared.txt").read()
        XCTAssertEqual(surviving, "user pre-existing", "user file must not be overwritten on first-gen collision")
        XCTAssertEqual(result.skipped.count, 1)
        XCTAssertEqual(result.skipped.first?.path.string, "copied/shared.txt")
    }

    /// Single-file `copy:` should get the same user-edit protection as the
    /// directory case — we share the merge helper, but an explicit test locks
    /// that in against drift.
    func testCopyFileKeepsUserEditNonInteractive() throws {
        let destination = fixturePath + "copy-file-edit"
        let sourceFile = fixturePath + "copy-file-edit-source.txt"
        if destination.exists { try destination.delete() }
        if sourceFile.exists { try sourceFile.delete() }
        defer {
            try? destination.delete()
            try? sourceFile.delete()
        }

        try sourceFile.write("v1")

        let template = GenesisTemplate(
            name: "CopyFileEdit",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceFile.absolute().string), path: "data.txt")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        try (destination + "data.txt").write("USER EDIT")
        try sourceFile.write("v2")

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

        let survived: String = try (destination + "data.txt").read()
        XCTAssertEqual(survived, "USER EDIT")
        XCTAssertEqual(result.skipped.count, 1)
    }

    /// A user edit to a file the template didn't change is not a conflict:
    /// there's nothing new to bring in, so the edit is kept silently even in
    /// `.error` mode, and the manifest keeps the original output as the base.
    func testUserEditWithUnchangedTemplateIsNotConflict() throws {
        let destination = fixturePath + "user-edit-unchanged-template"
        if destination.exists { try destination.delete() }
        defer { try? destination.delete() }

        func generate(_ contents: String, onConflict: ConflictResolution) throws -> WriteResult {
            try TemplateGenerator(
                template: GenesisTemplate(
                    name: "UserEditUnchanged",
                    path: "",
                    section: TemplateSection(files: [File(type: .contents(contents), path: "data.txt")])
                )
            )
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: onConflict, track: true)
        }

        try generate("v1", onConflict: .error)
        try (destination + "data.txt").write("USER EDIT")

        // Same template output: no conflict, user's edit untouched.
        let result = try generate("v1", onConflict: .error)
        XCTAssertEqual(try (destination + "data.txt").read(), "USER EDIT")
        XCTAssertEqual(result.files.first?.state, .unchanged)

        // The base is still "v1", so a later template change is detected as a
        // userEdit conflict rather than a first-gen collision.
        do {
            try generate("v2", onConflict: .error)
            XCTFail("expected ConflictsError")
        } catch let error as ConflictsError {
            XCTAssertEqual(error.conflicts.map(\.reason), [.userEdit])
        }
    }

    /// Same as above for a `copy:` file.
    func testCopyFileUserEditWithUnchangedSourceIsNotConflict() throws {
        let destination = fixturePath + "copy-edit-unchanged-source"
        let sourceFile = fixturePath + "copy-edit-unchanged-source.txt"
        if destination.exists { try destination.delete() }
        if sourceFile.exists { try sourceFile.delete() }
        defer {
            try? destination.delete()
            try? sourceFile.delete()
        }
        try sourceFile.write("v1")

        let template = GenesisTemplate(
            name: "CopyEditUnchanged",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceFile.absolute().string), path: "data.txt")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)

        try (destination + "data.txt").write("USER EDIT")

        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
        XCTAssertEqual(try (destination + "data.txt").read(), "USER EDIT")
        XCTAssertEqual(result.files.first?.state, .unchanged)
    }

    /// Empty directories in the source tree should be reproduced in the
    /// destination — recursiveChildren returns them, and we explicitly
    /// mkpath in the copy loop.
    func testCopyDirectoryPreservesEmptyDirectories() throws {
        let destination = fixturePath + "copy-empty-dirs"
        let sourceDir = fixturePath + "copy-empty-dirs-source"
        if destination.exists { try destination.delete() }
        if sourceDir.exists { try sourceDir.delete() }
        defer {
            try? destination.delete()
            try? sourceDir.delete()
        }

        try sourceDir.mkpath()
        try (sourceDir + "a.txt").write("a")
        try (sourceDir + "empty-subdir").mkpath()

        let template = GenesisTemplate(
            name: "CopyEmptyDirs",
            path: "",
            section: TemplateSection(files: [File(type: .copy(sourceDir.absolute().string), path: "copied")])
        )
        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertTrue((destination + "copied/empty-subdir").exists, "empty source dir must be reproduced")
        XCTAssertTrue((destination + "copied/empty-subdir").isDirectory)
    }

    // MARK: - Conflict resolution policy

    /// `onConflict: .error` must throw `ConflictsError` listing every conflict
    /// and leave the destination tree untouched. This is the v1 atomicity
    /// guarantee — half-written trees on conflict are the headline bug we're
    /// preventing.
    func testOnConflictErrorThrowsAndDoesNotWrite() throws {
        let destination = fixturePath + "on-conflict-error"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        // Set up a previous generation with two files we'll then edit.
        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        let firstTemplate = GenesisTemplate(name: "ErrorMode", path: "", section: TemplateSection(files: firstFiles))
        try TemplateGenerator(template: firstTemplate)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        try (destination + "A.swift").write("MY EDIT TO A")
        try (destination + "B.swift").write("MY EDIT TO B")

        // Bump the source so the template would otherwise overwrite us.
        let secondFiles = [
            File(type: .contents("a-new"), path: "A.swift"),
            File(type: .contents("b-new"), path: "B.swift"),
            File(type: .contents("c"), path: "C.swift"),
        ]
        let secondTemplate = GenesisTemplate(name: "ErrorMode", path: "", section: TemplateSection(files: secondFiles))
        let result = try TemplateGenerator(template: secondTemplate).generate(context: [:], interactive: false)

        // Snapshot disk state before the failing call so we can compare after.
        let aBefore: String = try (destination + "A.swift").read()
        let bBefore: String = try (destination + "B.swift").read()
        XCTAssertFalse((destination + "C.swift").exists)

        do {
            _ = try result.writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
            XCTFail("expected ConflictsError")
        } catch let error as ConflictsError {
            XCTAssertEqual(error.conflicts.count, 2)
            let paths = Set(error.conflicts.map { $0.path.string })
            XCTAssertTrue(paths.contains("A.swift"))
            XCTAssertTrue(paths.contains("B.swift"))
            for c in error.conflicts {
                XCTAssertEqual(c.reason, .userEdit)
            }
            XCTAssertTrue(error.description.contains("conflict"))
        }

        // Disk must be exactly as it was — no partial writes, no new files.
        let aAfter: String = try (destination + "A.swift").read()
        let bAfter: String = try (destination + "B.swift").read()
        XCTAssertEqual(aAfter, aBefore, "A.swift must not be touched on conflict-error throw")
        XCTAssertEqual(bAfter, bBefore, "B.swift must not be touched on conflict-error throw")
        XCTAssertFalse((destination + "C.swift").exists, "C.swift must not be created on conflict-error throw")
    }

    /// `.overwrite` makes the template win on every conflict — user edits are
    /// clobbered, diverged orphans are deleted.
    func testOnConflictOverwriteClobbersUserChanges() throws {
        let destination = fixturePath + "on-conflict-overwrite"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        try TemplateGenerator(
            template: GenesisTemplate(name: "Overwrite", path: "", section: TemplateSection(files: firstFiles))
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User edits A; B will become a diverged orphan.
        try (destination + "A.swift").write("MY EDIT")
        try (destination + "B.swift").write("MY EDIT TO ORPHAN")

        // Drop B from the template so it's an orphan; bump A's content.
        let secondFiles = [File(type: .contents("a-new"), path: "A.swift")]
        let result = try TemplateGenerator(
            template: GenesisTemplate(name: "Overwrite", path: "", section: TemplateSection(files: secondFiles))
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", onConflict: .overwrite, track: true)

        // A overwritten with template's new content; B deleted despite edits.
        let aAfter: String = try (destination + "A.swift").read()
        XCTAssertEqual(aAfter, "a-new")
        XCTAssertFalse((destination + "B.swift").exists)

        XCTAssertTrue(result.keptOrphans.isEmpty)
        XCTAssertEqual(result.modified.count, 1)
        XCTAssertEqual(result.removed.count, 1)
    }

    /// `.keep` is the symmetric opposite — user always wins.
    func testOnConflictKeepPreservesUserChanges() throws {
        let destination = fixturePath + "on-conflict-keep"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let firstFiles = [
            File(type: .contents("a"), path: "A.swift"),
            File(type: .contents("b"), path: "B.swift"),
        ]
        try TemplateGenerator(
            template: GenesisTemplate(name: "Keep", path: "", section: TemplateSection(files: firstFiles))
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", track: true)

        try (destination + "A.swift").write("MY EDIT")
        try (destination + "B.swift").write("ORPHAN EDIT")

        let secondFiles = [File(type: .contents("a-new"), path: "A.swift")]
        let result = try TemplateGenerator(
            template: GenesisTemplate(name: "Keep", path: "", section: TemplateSection(files: secondFiles))
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", onConflict: .keep, track: true)

        // Both files preserved as the user left them.
        let aAfter: String = try (destination + "A.swift").read()
        let bAfter: String = try (destination + "B.swift").read()
        XCTAssertEqual(aAfter, "MY EDIT")
        XCTAssertEqual(bAfter, "ORPHAN EDIT")

        XCTAssertEqual(result.skipped.map(\.path.string), ["A.swift"])
        XCTAssertEqual(result.keptOrphans.map(\.path.string), ["B.swift"])
        XCTAssertTrue(result.modified.isEmpty)
        XCTAssertTrue(result.removed.isEmpty)
    }

    /// New behavior in this release: top-level `.file` outputs (not just
    /// `.copy`) treat user edits as conflicts. Previously `.file` silently
    /// overwrote them — that asymmetry is gone.
    func testTopLevelFileUserEditIsConflict() throws {
        let destination = fixturePath + "top-level-conflict"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        // First gen.
        try TemplateGenerator(
            template: GenesisTemplate(
                name: "TopLevelConflict",
                path: "",
                section: TemplateSection(files: [File(type: .contents("v1"), path: "data.txt")])
            )
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", track: true)

        // User edits.
        try (destination + "data.txt").write("USER EDIT")

        // Second gen with new template content.
        let result = try TemplateGenerator(
            template: GenesisTemplate(
                name: "TopLevelConflict",
                path: "",
                section: TemplateSection(files: [File(type: .contents("v2"), path: "data.txt")])
            )
        )

        // .error mode should throw.
        do {
            _ = try result
                .generate(context: [:], interactive: false)
                .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
            XCTFail("expected ConflictsError")
        } catch let error as ConflictsError {
            XCTAssertEqual(error.conflicts.count, 1)
            XCTAssertEqual(error.conflicts.first?.reason, .userEdit)
        }
        let unchanged: String = try (destination + "data.txt").read()
        XCTAssertEqual(unchanged, "USER EDIT")
    }

    /// First-generation overlap with pre-existing user content is a `collision`,
    /// not a `userEdit`. The two are reported distinctly so the user knows
    /// whether the destination was previously generated or organically built.
    func testFirstGenCollisionReportsCollisionReason() throws {
        let destination = fixturePath + "first-gen-collision"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        try destination.mkpath()
        try (destination + "shared.txt").write("user pre-existing")

        let template = GenesisTemplate(
            name: "FirstGenCollision",
            path: "",
            section: TemplateSection(files: [File(type: .contents("from template"), path: "shared.txt")])
        )

        do {
            _ = try TemplateGenerator(template: template)
                .generate(context: [:], interactive: false)
                .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
            XCTFail("expected ConflictsError")
        } catch let error as ConflictsError {
            XCTAssertEqual(error.conflicts.count, 1)
            XCTAssertEqual(error.conflicts.first?.reason, .collision)
            XCTAssertEqual(error.conflicts.first?.path.string, "shared.txt")
        }
    }

    /// A diverged orphan (template removes a file the user has edited) reports
    /// reason `.divergedOrphan` and is treated atomically with other conflicts.
    func testDivergedOrphanReportsCorrectReason() throws {
        let destination = fixturePath + "diverged-orphan-reason"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        try TemplateGenerator(
            template: GenesisTemplate(
                name: "DivergedOrphan",
                path: "",
                section: TemplateSection(files: [
                    File(type: .contents("a"), path: "A.swift"),
                    File(type: .contents("b"), path: "B.swift"),
                ])
            )
        )
        .generate(context: [:], interactive: false)
        .writeFiles(path: destination, genesisVersion: "test", track: true)

        try (destination + "B.swift").write("USER EDITED ORPHAN-TO-BE")

        do {
            _ = try TemplateGenerator(
                template: GenesisTemplate(
                    name: "DivergedOrphan",
                    path: "",
                    section: TemplateSection(files: [File(type: .contents("a"), path: "A.swift")])
                )
            )
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
            XCTFail("expected ConflictsError")
        } catch let error as ConflictsError {
            XCTAssertEqual(error.conflicts.count, 1)
            XCTAssertEqual(error.conflicts.first?.reason, .divergedOrphan)
        }

        // Disk untouched.
        let preserved: String = try (destination + "B.swift").read()
        XCTAssertEqual(preserved, "USER EDITED ORPHAN-TO-BE")
    }

    /// Clean regenerations have nothing to conflict with — `.error` mode is a
    /// no-op for them. Important guarantee for CI workflows: as long as
    /// nobody hand-edits, regeneration "just works" in non-interactive mode.
    func testCleanRegenerationDoesNotTriggerErrorMode() throws {
        let destination = fixturePath + "clean-regen-error-mode"
        if destination.exists {
            try destination.delete()
        }
        defer { try? destination.delete() }

        let files = [File(type: .contents("a"), path: "A.swift")]
        let template = GenesisTemplate(name: "CleanRegen", path: "", section: TemplateSection(files: files))

        try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        // Re-run with .error — no edits = no conflicts = no throw.
        let result = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: .error, track: true)
        XCTAssertEqual(result.unchanged.count, 1)
    }

    /// `ConflictsError.description` should mention every conflicting path so
    /// users can act on the message without re-running.
    func testConflictsErrorDescriptionListsEveryPath() throws {
        let conflicts = [
            Conflict(path: "Sources/A.swift", reason: .userEdit),
            Conflict(path: "README.md", reason: .collision),
            Conflict(path: "old/B.swift", reason: .divergedOrphan),
        ]
        let error = ConflictsError(conflicts: conflicts)
        let text = error.description
        XCTAssertTrue(text.contains("Sources/A.swift"))
        XCTAssertTrue(text.contains("README.md"))
        XCTAssertTrue(text.contains("old/B.swift"))
        XCTAssertTrue(text.contains("modified"))
        XCTAssertTrue(text.contains("collision"))
        XCTAssertTrue(text.contains("orphan"))
        XCTAssertTrue(text.contains("--on-conflict"))
    }

    // MARK: - Atomicity / failure paths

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
            .writeFiles(path: destination, genesisVersion: "test", track: true)

        XCTAssertTrue((destination + "copied/one.txt").exists)

        // Simulate the source disappearing between generate() and writeFiles() —
        // e.g. a concurrent cleanup, network FS flake, or author error.
        try sourceDir.delete()

        let secondGen = try TemplateGenerator(template: template)
            .generate(context: [:], interactive: false)
        XCTAssertThrowsError(try secondGen.writeFiles(path: destination, genesisVersion: "test", track: true))

        // Destination tree must survive the failed regen.
        XCTAssertTrue((destination + "copied").exists, "destination must not be destroyed on copy failure")
        XCTAssertTrue((destination + "copied/one.txt").exists, "original file must survive")
        let content: String = try (destination + "copied/one.txt").read()
        XCTAssertEqual(content, "original")
    }
}
