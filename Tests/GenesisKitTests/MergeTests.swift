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

    func objectCount() throws -> Int {
        let root = destination + ".genesis/objects"
        guard root.exists else { return 0 }
        return try root.recursiveChildren().filter { $0.isFile }.count
    }

    // MARK: - Object store

    func testGeneratedFilesAreStoredAsObjects() throws {
        try generate(["a.txt": "one\n", "b.txt": "two\n"])

        let store = ObjectStore(destination: destination)
        let hash = try XCTUnwrap(manifestHash("a.txt"))
        XCTAssertEqual(store.read(hash), Data("one\n".utf8))
        XCTAssertEqual(try objectCount(), 2)
    }

    func testUnreferencedObjectsArePruned() throws {
        try generate(["a.txt": "v1\n"])
        try generate(["a.txt": "v2\n"])

        XCTAssertEqual(try objectCount(), 1)
        let store = ObjectStore(destination: destination)
        XCTAssertNotNil(store.read(try XCTUnwrap(manifestHash("a.txt"))))
    }

    func testObjectsSharedBetweenTemplatesAreKept() throws {
        try generate(["a.txt": "same\n"], name: "One")
        try generate(["b.txt": "same\n"], name: "Two")
        try generate(["b.txt": "changed\n"], name: "Two")

        let store = ObjectStore(destination: destination)
        XCTAssertNotNil(store.read(try XCTUnwrap(manifestHash("a.txt", name: "One"))))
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
        // A manifest from before the object store existed has hashes but no objects.
        try generate(["a.txt": "one\ntwo\n"])
        try (destination + ".genesis/objects").delete()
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

    func testReportObjectsSurvivePruning() throws {
        try generate(["a.txt": "1\n"])
        try write("a.txt", "2\n")
        let result = try generate(["a.txt": "3\n"])

        // "ours" (2) is only referenced by the report, and must not be pruned.
        let entry = try XCTUnwrap(result.conflictReport?.conflicts.first)
        XCTAssertEqual(try read(XCTUnwrap(entry.ours)), "2\n")
        XCTAssertEqual(try read(XCTUnwrap(entry.base)), "1\n")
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
}
