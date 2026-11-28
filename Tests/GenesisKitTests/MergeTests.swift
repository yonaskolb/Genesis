@testable import GenesisKit
import PathKit
import XCTest

/// 3-way merging against the object store, the conflict report, and object
/// pruning.
public class MergeTests: XCTestCase {

    var destination: Path!

    public override func setUpWithError() throws {
        destination = Path.temporary + "genesis-merge-tests-\(UUID().uuidString)"
        try destination.mkpath()
    }

    public override func tearDownWithError() throws {
        try? destination.delete()
    }

    @discardableResult
    func generate(
        _ files: [String: String],
        name: String = "Merge",
        onConflict: ConflictResolution = .merge,
        track: Bool = true
    ) throws -> WriteResult {
        let section = TemplateSection(files: files.sorted { $0.key < $1.key }.map {
            File(type: .contents($0.value), path: $0.key)
        })
        return try TemplateGenerator(template: GenesisTemplate(name: name, path: "", section: section))
            .generate(context: ["flavour": "test"], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: onConflict, track: track)
    }

    func read(_ path: String) throws -> String {
        return try (destination + path).read()
    }

    func write(_ path: String, _ contents: String) throws {
        try (destination + path).write(contents)
    }

    func manifestHash(_ path: String, name: String = "Merge") throws -> String? {
        return try Manifest.read(from: Manifest.path(in: destination, templateName: name))?
            .files.first { $0.path == path }?.hash
    }

    func baseFiles(_ name: String = "Merge") throws -> [String] {
        let root = destination + ".genesis/base/\(name)"
        guard root.exists else { return [] }
        return try root.recursiveChildren().filter { $0.isFile }
            .map { String($0.string.dropFirst(root.string.count + 1)) }
            .sorted()
    }

    // MARK: - Base mirror

    func testGeneratedFilesAreMirroredAsBase() throws {
        try generate(["a.txt": "one\n", "Sources/b.txt": "two\n"])

        XCTAssertEqual(try baseFiles(), ["Sources/b.txt", "a.txt"])
        XCTAssertEqual(try read(".genesis/base/Merge/a.txt"), "one\n")
        XCTAssertEqual(try read(".genesis/.gitignore"), "# Written by Genesis. Conflict reports are temporary, so don't commit them.\nconflicts/\n")
    }

    func testMirrorHoldsTemplateOutputNotMergedResult() throws {
        try generate(["a.txt": "header\nmiddle\nfooter\n"])
        try write("a.txt", "header (edited)\nmiddle\nfooter\n")
        try generate(["a.txt": "header\nmiddle\nfooter v2\n"])

        XCTAssertEqual(try read(".genesis/base/Merge/a.txt"), "header\nmiddle\nfooter v2\n")
    }

    func testMirrorDropsFilesNoLongerGenerated() throws {
        try generate(["a.txt": "a\n", "Sources/b.txt": "b\n"])
        try generate(["a.txt": "a2\n"])

        XCTAssertEqual(try baseFiles(), ["a.txt"])
        XCTAssertFalse((destination + ".genesis/base/Merge/Sources").exists)
    }

    func testKeptFileMirrorStaysAtAppliedOutput() throws {
        try generate(["a.txt": "v1\n"])
        try write("a.txt", "mine\n")
        try generate(["a.txt": "v2\n"], onConflict: .keep)

        XCTAssertEqual(try read(".genesis/base/Merge/a.txt"), "v1\n")
    }

    func testEditedMirrorIsNotUsedAsBase() throws {
        try generate(["a.txt": "one\ntwo\n"])
        try write(".genesis/base/Merge/a.txt", "tampered\n")
        try write("a.txt", "one (edited)\ntwo\n")

        try generate(["a.txt": "one\ntwo (template)\n"])

        // Falls back to whole-file markers instead of merging against a wrong base.
        XCTAssertTrue(try read("a.txt").hasPrefix("<<<<<<< yours\none (edited)\ntwo\n=======\n"))
    }

    // MARK: - Merging

    func testNonOverlappingChangesMergeCleanly() throws {
        try generate(["a.txt": "header\nmiddle\nfooter\n"])
        try write("a.txt", "header (edited)\nmiddle\nfooter\n")

        let result = try generate(["a.txt": "header\nmiddle\nfooter v2\n"], onConflict: .error)

        XCTAssertEqual(try read("a.txt"), "header (edited)\nmiddle\nfooter v2\n")
        XCTAssertEqual(result.merged.map(\.path.string), ["a.txt"])
        XCTAssertNil(result.conflictReport)
        // The base for next time is the new template output, not the merge.
        XCTAssertEqual(try manifestHash("a.txt"), Hasher.sha256("header\nmiddle\nfooter v2\n"))
    }

    func testOverwriteSkipsMerging() throws {
        try generate(["a.txt": "header\nmiddle\nfooter\n"])
        try write("a.txt", "header (edited)\nmiddle\nfooter\n")

        try generate(["a.txt": "header\nmiddle\nfooter v2\n"], onConflict: .overwrite)

        XCTAssertEqual(try read("a.txt"), "header\nmiddle\nfooter v2\n")
    }

    func testOverlappingChangesWriteMarkersAndReport() throws {
        try generate(["a.txt": "value = 1\n"])
        try write("a.txt", "value = 2\n")

        let result = try generate(["a.txt": "value = 3\n"])

        let merged = try read("a.txt")
        XCTAssertTrue(merged.contains("<<<<<<< yours\nvalue = 2\n"))
        XCTAssertTrue(merged.contains("||||||| base\nvalue = 1\n"))
        XCTAssertTrue(merged.contains("=======\nvalue = 3\n>>>>>>> template"))
        XCTAssertEqual(result.conflicted.map(\.path.string), ["a.txt"])

        let reportPath = try XCTUnwrap(result.conflictReportPath)
        XCTAssertEqual(reportPath, ConflictReport.path(in: destination, templateName: "Merge"))
        let report = try XCTUnwrap(ConflictReport.read(from: reportPath))
        XCTAssertEqual(report.template, "Merge")
        XCTAssertEqual(report.options["flavour"] as? String, "test")
        let entry = try XCTUnwrap(report.conflicts.first)
        XCTAssertEqual(entry.path, "a.txt")
        XCTAssertEqual(entry.reason, .userEdit)
        XCTAssertEqual(entry.status, .conflictMarkers)
        XCTAssertEqual(try read(XCTUnwrap(entry.base)), "value = 1\n")
        XCTAssertEqual(try read(XCTUnwrap(entry.ours)), "value = 2\n")
        XCTAssertEqual(try read(XCTUnwrap(entry.theirs)), "value = 3\n")

        // Base for the next run is the new template output.
        XCTAssertEqual(try manifestHash("a.txt"), Hasher.sha256("value = 3\n"))
    }

    func testCollisionWritesWholeFileMarkers() throws {
        try write("a.txt", "mine\n")

        let result = try generate(["a.txt": "template\n"])

        XCTAssertEqual(try read("a.txt"), "<<<<<<< yours\nmine\n=======\ntemplate\n>>>>>>> template\n")
        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(entry.reason, .collision)
        XCTAssertNil(entry.base)
    }

    func testMissingBaseObjectFallsBackToWholeFileMarkers() throws {
        // E.g. a manifest from before the base mirror existed.
        try generate(["a.txt": "one\ntwo\n"])
        try (destination + ".genesis/base").delete()
        try write("a.txt", "one (edited)\ntwo\n")

        try generate(["a.txt": "one\ntwo (template)\n"])

        XCTAssertEqual(
            try read("a.txt"),
            "<<<<<<< yours\none (edited)\ntwo\n=======\none\ntwo (template)\n>>>>>>> template\n"
        )
    }

    func testDivergedOrphanIsKeptAndReported() throws {
        try generate(["a.txt": "a\n", "b.txt": "b\n"])
        try write("b.txt", "b edited\n")

        let result = try generate(["a.txt": "a\n"])

        XCTAssertEqual(try read("b.txt"), "b edited\n")
        XCTAssertEqual(result.keptOrphans.map(\.path.string), ["b.txt"])
        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(entry.reason, .divergedOrphan)
        XCTAssertEqual(entry.status, .keptLocal)
        XCTAssertEqual(try read(XCTUnwrap(entry.base)), "b\n")
        XCTAssertNil(entry.theirs)
    }

    // MARK: - Keep

    func testKeepRetainsBaseForNextGeneration() throws {
        try generate(["a.txt": "v1\n"])
        try write("a.txt", "mine\n")

        let result = try generate(["a.txt": "v2\n"], onConflict: .keep)
        XCTAssertEqual(result.skipped.map(\.path.string), ["a.txt"])
        XCTAssertEqual(try manifestHash("a.txt"), Hasher.sha256("v1\n"))

        // Still recognised as the user's edit of a generated file.
        XCTAssertThrowsError(try generate(["a.txt": "v3\n"], onConflict: .error)) { error in
            XCTAssertEqual((error as? ConflictsError)?.conflicts.map(\.reason), [.userEdit])
        }
    }

    // MARK: - Report lifecycle

    func testRefreshDropsResolvedEntriesAndDeletesReport() throws {
        try generate(["a.txt": "1\n", "b.txt": "1\n"])
        try write("a.txt", "2\n")
        try write("b.txt", "2\n")
        let result = try generate(["a.txt": "3\n", "b.txt": "3\n"])
        let reportPath = try XCTUnwrap(result.conflictReportPath)

        try write("a.txt", "resolved\n")
        var remaining = try ConflictReport.refresh(at: reportPath, destination: destination)
        XCTAssertEqual(remaining.map(\.path), ["b.txt"])
        XCTAssertTrue(reportPath.exists)

        try write("b.txt", "resolved\n")
        remaining = try ConflictReport.refresh(at: reportPath, destination: destination)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertFalse(reportPath.exists)
    }

    func testResolvedFileIsNotAConflictOnNextGeneration() throws {
        try generate(["a.txt": "1\n"])
        try write("a.txt", "2\n")
        try generate(["a.txt": "3\n"])
        try write("a.txt", "2 and 3\n")

        let result = try generate(["a.txt": "3\n"], onConflict: .error)

        XCTAssertEqual(try read("a.txt"), "2 and 3\n")
        XCTAssertNil(result.conflictReport)
        XCTAssertFalse(ConflictReport.path(in: destination, templateName: "Merge").exists)
    }

    func testReportCopiesAreReadable() throws {
        try generate(["a.txt": "1\n"])
        try write("a.txt", "2\n")
        let result = try generate(["a.txt": "3\n"])

        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(entry.base, ".genesis/conflicts/Merge/base/a.txt")
        XCTAssertEqual(entry.ours, ".genesis/conflicts/Merge/ours/a.txt")
        XCTAssertEqual(entry.theirs, ".genesis/conflicts/Merge/theirs/a.txt")
        XCTAssertEqual(try read(XCTUnwrap(entry.ours)), "2\n")
        XCTAssertEqual(try read(XCTUnwrap(entry.base)), "1\n")

        // Resolving removes the report and its copies.
        try write("a.txt", "2 and 3\n")
        try ConflictReport.refresh(at: XCTUnwrap(result.conflictReportPath), destination: destination)
        XCTAssertFalse((destination + ".genesis/conflicts").exists)
        XCTAssertTrue((destination + ".genesis/base/Merge/a.txt").exists)
    }

    func testAgentPromptListsConflicts() throws {
        try generate(["a.txt": "1\n"])
        try write("a.txt", "2\n")
        let result = try generate(["a.txt": "3\n"])

        let prompt = try XCTUnwrap(result.conflictReport).agentPrompt(reportPath: ".genesis/conflicts/Merge.json")
        XCTAssertTrue(prompt.contains(".genesis/conflicts/Merge.json"))
        XCTAssertTrue(prompt.contains("- a.txt (user_edit, conflict_markers)"))
    }

    func testConflictMarkerDetection() {
        XCTAssertTrue(TextMerge.containsConflictMarkers("a\n<<<<<<< yours\nb\n=======\nc\n>>>>>>> template\n"))
        XCTAssertFalse(TextMerge.containsConflictMarkers("a\n=======\nb\n"))
        XCTAssertFalse(TextMerge.containsConflictMarkers(">>>>>>> template\n<<<<<<< yours\n"))
    }

    // MARK: - Untracked

    func testUntrackedGenerationsDoNotPruneEachOther() throws {
        try generate(["Sources/Login/Login.swift": "struct Login {}\n"], name: "Component", track: false)
        let result = try generate(["Sources/Profile/Profile.swift": "struct Profile {}\n"], name: "Component", track: false)

        XCTAssertEqual(try read("Sources/Login/Login.swift"), "struct Login {}\n")
        XCTAssertEqual(try read("Sources/Profile/Profile.swift"), "struct Profile {}\n")
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertFalse((destination + ".genesis").exists)
    }

    func testUntrackedTreatsExistingFilesAsCollisions() throws {
        try write("a.txt", "mine\n")

        let result = try generate(["a.txt": "template\n"], track: false)

        XCTAssertEqual(try read("a.txt"), "<<<<<<< yours\nmine\n=======\ntemplate\n>>>>>>> template\n")
        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(entry.reason, .collision)
        XCTAssertEqual(try read(XCTUnwrap(entry.ours)), "mine\n")
        XCTAssertFalse(Manifest.path(in: destination, templateName: "Merge").exists)

        // Once resolved, nothing is left in .genesis.
        try write("a.txt", "resolved\n")
        try ConflictReport.refresh(at: XCTUnwrap(result.conflictReportPath), destination: destination)
        XCTAssertFalse((destination + ".genesis").exists)
    }

    func testUntrackedIgnoresExistingManifest() throws {
        try generate(["a.txt": "a\n", "b.txt": "b\n"])
        let result = try generate(["c.txt": "c\n"], track: false)

        // A tracked manifest from before is neither used for pruning nor rewritten.
        XCTAssertTrue((destination + "a.txt").exists)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertNotNil(try manifestHash("a.txt"))
        XCTAssertNil(try manifestHash("c.txt"))
    }

    func testTrackDefaultsToTemplateSetting() throws {
        func write(track: Bool) throws {
            let section = TemplateSection(files: [File(type: .contents("x"), path: "x.txt")], track: track)
            try TemplateGenerator(template: GenesisTemplate(name: "Default\(track)", path: "", section: section))
                .generate(context: [:], interactive: false)
                .writeFiles(path: destination, genesisVersion: "test")
        }
        try write(track: true)
        try write(track: false)
        XCTAssertTrue(Manifest.path(in: destination, templateName: "Defaulttrue").exists)
        XCTAssertFalse(Manifest.path(in: destination, templateName: "Defaultfalse").exists)
    }

    func testTrackIsDecodedFromTemplate() throws {
        let tracked = try GenesisTemplate(path: "template.yml", string: "track: true\nfiles: []\n")
        let untracked = try GenesisTemplate(path: "template.yml", string: "files: []\n")
        XCTAssertTrue(tracked.section.track)
        XCTAssertFalse(untracked.section.track)
    }

    // MARK: - Renames

    @discardableResult
    func generateNamed(
        _ name: String,
        body: String = "let value = 1\n",
        extra: [File] = [],
        onConflict: ConflictResolution = .merge
    ) throws -> WriteResult {
        let files = [File(type: .contents("struct {{ name }} {}\n\(body)"), path: "Sources/{{ name }}/{{ name }}.swift")] + extra
        return try TemplateGenerator(template: GenesisTemplate(name: "Rename", path: "", section: TemplateSection(files: files)))
            .generate(context: ["name": name], interactive: false)
            .writeFiles(path: destination, genesisVersion: "test", onConflict: onConflict, track: true)
    }

    func testUneditedRenamedFileIsMoved() throws {
        try generateNamed("Foo")
        let result = try generateNamed("Bar")

        XCTAssertEqual(try read("Sources/Bar/Bar.swift"), "struct Bar {}\nlet value = 1\n")
        XCTAssertFalse((destination + "Sources/Foo").exists)
        XCTAssertEqual(result.renamed.map(\.path.string), ["Sources/Bar/Bar.swift"])
        XCTAssertEqual(result.renamed.first?.previousPath?.string, "Sources/Foo/Foo.swift")
        XCTAssertTrue(result.created.isEmpty)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertTrue(result.changedDescription().contains("Sources/Foo/Foo.swift → Sources/Bar/Bar.swift"))
    }

    func testEditsFollowRenamedFile() throws {
        try generateNamed("Foo")
        try write("Sources/Foo/Foo.swift", "struct Foo {}\nlet value = 1\n// my note\n")

        let result = try generateNamed("Bar", onConflict: .error)

        XCTAssertEqual(try read("Sources/Bar/Bar.swift"), "struct Bar {}\nlet value = 1\n// my note\n")
        XCTAssertFalse((destination + "Sources/Foo/Foo.swift").exists)
        XCTAssertEqual(result.renamed.map(\.path.string), ["Sources/Bar/Bar.swift"])
        XCTAssertNil(result.conflictReport)
        // The base mirror follows too.
        XCTAssertEqual(try baseFiles("Rename"), ["Sources/Bar/Bar.swift"])
    }

    func testConflictingRenameWritesMarkersAtNewPath() throws {
        try generateNamed("Foo")
        try write("Sources/Foo/Foo.swift", "struct Foo { var mine = 0 }\nlet value = 1\n")

        let result = try generateNamed("Bar")

        let merged = try read("Sources/Bar/Bar.swift")
        XCTAssertTrue(merged.contains("<<<<<<< yours\nstruct Foo { var mine = 0 }\n"))
        XCTAssertTrue(merged.contains("=======\nstruct Bar {}\n>>>>>>> template"))
        XCTAssertFalse((destination + "Sources/Foo/Foo.swift").exists)
        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(entry.path, "Sources/Bar/Bar.swift")
        XCTAssertEqual(entry.previousPath, "Sources/Foo/Foo.swift")
        XCTAssertEqual(try read(XCTUnwrap(entry.ours)), "struct Foo { var mine = 0 }\nlet value = 1\n")
    }

    func testKeepingConflictingRenameLeavesOldFile() throws {
        try generateNamed("Foo")
        try write("Sources/Foo/Foo.swift", "struct Foo { var mine = 0 }\nlet value = 1\n")

        let result = try generateNamed("Bar", onConflict: .keep)

        XCTAssertEqual(try read("Sources/Foo/Foo.swift"), "struct Foo { var mine = 0 }\nlet value = 1\n")
        XCTAssertEqual(try read("Sources/Bar/Bar.swift"), "struct Bar {}\nlet value = 1\n")
        XCTAssertEqual(result.created.map(\.path.string), ["Sources/Bar/Bar.swift"])
        XCTAssertEqual(result.keptOrphans.map(\.path.string), ["Sources/Foo/Foo.swift"])
    }

    func testAmbiguousRenameFallsBackToCreateAndOrphan() throws {
        // Two files from one entry via an array context: no unambiguous pairing.
        func generateMany(_ names: [String]) throws -> WriteResult {
            let file = File(type: .contents("struct {{ name }} {}\n"), path: "{{ name }}.swift", context: "items")
            return try TemplateGenerator(template: GenesisTemplate(name: "Many", path: "", section: TemplateSection(files: [file])))
                .generate(context: ["items": names.map { ["name": $0] }], interactive: false)
                .writeFiles(path: destination, genesisVersion: "test", track: true)
        }
        _ = try generateMany(["A", "B"])
        let result = try generateMany(["C", "D"])

        XCTAssertTrue(result.renamed.isEmpty)
        XCTAssertEqual(result.created.count, 2)
        XCTAssertEqual(result.removed.count, 2)
    }

    func testManifestRecordsOrigin() throws {
        try generateNamed("Foo")
        let manifest = try XCTUnwrap(Manifest.read(from: Manifest.path(in: destination, templateName: "Rename")))
        XCTAssertEqual(manifest.files.first?.origin, "Sources/{{ name }}/{{ name }}.swift <- contents")
    }

    // MARK: - Plan (diff)

    func planNamed(_ name: String, body: String = "let value = 1\n", onConflict: ConflictResolution = .merge) throws -> [PlannedChange] {
        let files = [File(type: .contents("struct {{ name }} {}\n\(body)"), path: "Sources/{{ name }}/{{ name }}.swift")]
        return try TemplateGenerator(template: GenesisTemplate(name: "Rename", path: "", section: TemplateSection(files: files)))
            .generate(context: ["name": name], interactive: false)
            .plan(path: destination, onConflict: onConflict, track: true)
    }

    func testPlanWritesNothing() throws {
        try generateNamed("Foo")
        try write("Sources/Foo/Foo.swift", "struct Foo {}\nlet value = 1\n// mine\n")
        let before = try destination.recursiveChildren().filter { $0.isFile }.map { $0.string }.sorted()

        let changes = try planNamed("Bar")

        let after = try destination.recursiveChildren().filter { $0.isFile }.map { $0.string }.sorted()
        XCTAssertEqual(before, after)
        let change = try XCTUnwrap(changes.first)
        XCTAssertEqual(change.state, .renamed)
        XCTAssertEqual(change.previousPath?.string, "Sources/Foo/Foo.swift")
        XCTAssertEqual(change.previousCurrent, Data("struct Foo {}\nlet value = 1\n// mine\n".utf8))
        XCTAssertEqual(change.proposed, Data("struct Bar {}\nlet value = 1\n// mine\n".utf8))
        XCTAssertEqual(change.base, Data("struct Foo {}\nlet value = 1\n".utf8))
        XCTAssertEqual(change.templateOutput, Data("struct Bar {}\nlet value = 1\n".utf8))
        XCTAssertTrue(change.changesDisk)
    }

    func testPlanMatchesWriteResult() throws {
        try generate(["a.txt": "1\n", "b.txt": "b\n", "c.txt": "c\n"])
        try write("a.txt", "2\n")

        let section = TemplateSection(files: [File(type: .contents("3\n"), path: "a.txt"), File(type: .contents("b2\n"), path: "b.txt")])
        let result = try TemplateGenerator(template: GenesisTemplate(name: "Merge", path: "", section: section))
            .generate(context: [:], interactive: false)
        let changes = try result.plan(path: destination, track: true)
        let states = Dictionary(uniqueKeysWithValues: changes.map { ($0.path.string, $0.state) })
        XCTAssertEqual(states, ["a.txt": .conflicted, "b.txt": .modified, "c.txt": .removed])
        XCTAssertTrue(String(decoding: try XCTUnwrap(changes.first?.proposed), as: UTF8.self).contains("<<<<<<< yours"))

        let written = try result.writeFiles(path: destination, genesisVersion: "test", track: true)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: written.files.map { ($0.path.string, $0.state) }), states)
    }

    func testPlanWithNoChanges() throws {
        try generateNamed("Foo")
        let changes = try planNamed("Foo")
        XCTAssertFalse(changes.contains { $0.changesDisk })
        XCTAssertFalse(changes.contains { $0.templateChanged })
    }
}
