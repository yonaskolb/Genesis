import Foundation
import PathKit
import Stencil
import StencilSwiftKit
import SwiftCLI

public typealias Context = [String: Any]
public class TemplateGenerator {

    let template: GenesisTemplate
    let environment: Environment
    var interactive = true
    var answers: [Answer] = []

    public init(template: GenesisTemplate, environment: Environment? = nil) throws {
        self.template = template
        if let environment = environment {
            self.environment = environment
        } else {
            var environment = stencilSwiftEnvironment()
            environment.loader = FileSystemLoader(paths: [template.path.parent()])
            self.environment = environment
        }
    }

    public func generate(context: Context, interactive: Bool) throws -> GenerationResult {
        self.interactive = interactive
        answers = []
        var context: Context = context
        let generatedFiles = try generateSection(template.section, templateDirectory: template.path.parent(), context: &context)
        return GenerationResult(
            templateName: template.name,
            templatePath: template.path,
            files: generatedFiles,
            context: context,
            answers: answers
        )
    }

    fileprivate func getOptionValue(_ option: Option, context: inout Context) throws {
        defer {
            switch option.type {
            case .array:
                // split string into array
                if let value = context[option.name] as? String, option.options == nil {
                    context[option.name] = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                }
            default:
                break
            }
        }

        if context[option.name] != nil {
            // found existing option
            return
        }

        if let value = option.value {
            // found default option
            context[option.name] = try replaceString(value, context: context)
            return
        }

        if !interactive {
            if option.required {
                throw GeneratorError.missingOption(option)
            } else {
                return
            }
        }

        let question = try option.question.flatMap { try replaceString($0, context: context) } ?? option.name

        switch option.type {
        case .choice: context[option.name] = Input.readOption(options: option.choices, prompt: question)
        case .string: context[option.name] = Input.readLine(prompt: question)
        case .boolean: context[option.name] = Input.readBool(prompt: question)
        case .array:
            if let options = option.options {
                var array: [Context] = []
                func addItem() throws {
                    if Input.readBool(prompt: question) {
                        var childContext = Context()
                        for childOption in options {
                            try getOptionValue(childOption, context: &childContext)
                        }
                        array.append(childContext)
                        context[option.name] = array
                        try addItem()
                    }
                }
                try addItem()
            } else {
                context[option.name] = Input.readLine(prompt: question)
            }
        }

        answers.append(Answer(question: question, answer: context[option.name] as Any))

        //        if let branch = option.branch[answerString] {
        //            var branchContext: Context = [:]
        //
        //            try generateSection(branch, path: path, context: &branchContext)
        //            switch option.set {
        //            case .name:
        //                break
        //            case .array:
        //                var array = context[option.name] as! [Context]
        //                array.append(branchContext)
        //                context[option.name] = array
        //            }
        //        }
        //        if let repeatAnswer = option.repeatAnswer, answerString == repeatAnswer {
        //            try checkOption(option, path: path, context: &context)
        //        }
    }

    func replaceString(_ string: String, context: Context) throws -> String {
        if string.contains("{") {
            return try environment.renderTemplate(string: string, context: context)
        } else {
            return string
        }
    }

    func generateSection(_ section: TemplateSection, templateDirectory: Path, context: inout Context) throws -> [GeneratedFile] {
        for option in section.options {
            try getOptionValue(option, context: &context)
        }

        var generatedFiles: [GeneratedFile] = []

        func generateFile(_ file: File, context: Context) throws {

            if let include = file.include {
                let expression = "{% if \(include) %}true{% endif %}"
                let parsedIf = try replaceString(expression, context: context)
                if parsedIf == "" {
                    return
                }
            }
            let replacedPath = try replaceString(file.path, context: context)
            let contents: GeneratedFile.Contents
            var source: String?
            switch file.type {
                case let .template(path):
                    let string = try environment.renderTemplate(name: path, context: context)
                    contents = GeneratedFile.Contents.file(string)
                    source = path
                case let .contents(string):
                    let string = try replaceString(string, context: context)
                    contents = .file(string)
                case .directory:
                    contents = .directory
                case .copy(let path):
                    contents = .copy(templateDirectory + path)
                    source = path
            }
            let generatedFile = GeneratedFile(path: Path(replacedPath), contents: contents, source: source)
            generatedFiles.append(generatedFile)
        }

        for file in section.files {
            if let fileContextPath = file.context, let fileContext = context[fileContextPath] {
                if let array = fileContext as? [Context] {
                    for element in array {
                        try generateFile(file, context: element)
                    }
                } else if let context = fileContext as? Context {
                    try generateFile(file, context: context)
                } else {
                    try generateFile(file, context: context)
                }
            } else {
                try generateFile(file, context: context)
            }
        }

        return generatedFiles
    }
}

public struct Answer: Equatable {
    public let question: String
    public let answer: Any

    public static func == (lhs: Answer, rhs: Answer) -> Bool {
        return lhs.question == rhs.question &&
            String(describing: lhs.answer) == String(describing: rhs.answer)
    }
}

public enum GeneratorError: Error {
    case templateSyntax(TemplateSyntaxError)
    case missingTemplate(TemplateDoesNotExist)
    case missingOption(Option)
    case pathOutsideRoot(path: Path, root: Path)
}

public struct GenerationResult {
    public let templateName: String
    /// Path of the template manifest that produced this result. Recorded in
    /// the conflict report so a resolver can read the source templates.
    public let templatePath: Path?
    public let files: [GeneratedFile]
    public let context: Context
    public let answers: [Answer]

    public init(
        templateName: String,
        templatePath: Path? = nil,
        files: [GeneratedFile],
        context: Context,
        answers: [Answer]
    ) {
        self.templateName = templateName
        self.templatePath = templatePath
        self.files = files
        self.context = context
        self.answers = answers
    }

    /// Writes the generated files to disk and updates the manifest, the
    /// object store and the conflict report.
    ///
    /// Internally this runs in three phases — plan (read-only scan, including
    /// 3-way merges against the object store), resolve (apply `onConflict`
    /// policy to any remaining divergences), apply (perform writes and
    /// deletes). The split exists so `.error` mode can throw before any disk
    /// mutation, and so `.prompt` can ask all questions up front rather than
    /// mid-write.
    @discardableResult
    public func writeFiles(
        path: Path,
        genesisVersion: String = "unknown",
        onConflict: ConflictResolution = .merge
    ) throws -> WriteResult {
        let previousManifest = try Manifest.read(from: Manifest.path(in: path, templateName: templateName))
        // Flatten previous manifest entries into a path→hash dict for O(1)
        // lookup during the per-file three-way compare.
        let previousEntries: [String: String] = previousManifest
            .map { Dictionary(uniqueKeysWithValues: $0.files.map { ($0.path, $0.hash) }) }
            ?? [:]
        let store = ObjectStore(destination: path)
        let planner = Planner(
            root: path,
            previousEntries: previousEntries,
            store: store,
            mergeEnabled: onConflict != .overwrite
        )

        // Phase 1: plan — read-only walk that classifies every path into a
        // PlanItem and records any conflicts. No disk writes here.
        var plan = Plan()
        for file in files {
            let absPath = path + file.path
            switch file.contents {
                case .file(let contents):
                    try planner.planContent(
                        newData: Data(contents.utf8),
                        writeOp: .writeString(contents),
                        absPath: absPath,
                        relPath: file.path.string,
                        source: file.source,
                        plan: &plan
                    )
                case .directory:
                    plan.append(.init(
                        absPath: absPath,
                        relPath: file.path.string,
                        op: .mkdir,
                        resultState: absPath.exists ? .unchanged : .created
                    ))
                case .copy(let sourcePath):
                    try planner.planCopy(
                        source: sourcePath,
                        destination: absPath,
                        manifestPath: file.path,
                        templateSource: file.source,
                        plan: &plan
                    )
            }
        }
        if let previous = previousManifest {
            try planner.planOrphans(previous: previous, plan: &plan)
        }

        // Phase 2: resolve conflicts. `.error` short-circuits before any
        // mutation; the destination is untouched on throw.
        let collectedConflicts = plan.items.compactMap { $0.pendingConflict?.conflict }
        if !collectedConflicts.isEmpty {
            switch onConflict {
                case .error:
                    throw ConflictsError(conflicts: collectedConflicts)
                case .prompt:
                    // Without a TTY, prompting would block on a closed stream.
                    // Fall back to .error so the caller sees the conflict list.
                    if !stdinIsATerminal() {
                        throw ConflictsError(conflicts: collectedConflicts)
                    }
                    resolveConflicts(plan: &plan) { pending in
                        var choices: [String] = []
                        if pending.markers != nil { choices.append("merge") }
                        choices.append(pending.conflict.reason == .divergedOrphan ? "delete" : "overwrite")
                        choices.append("keep")
                        let answer = Input.readOption(options: choices, prompt: pending.prompt + " (\(choices.joined(separator: "/")))")
                        switch answer {
                            case "merge": return .merge
                            case "keep": return .keep
                            default: return .overwrite
                        }
                    }
                case .overwrite:
                    resolveConflicts(plan: &plan) { _ in .overwrite }
                case .keep:
                    resolveConflicts(plan: &plan) { _ in .keep }
                case .merge:
                    resolveConflicts(plan: &plan) { _ in .merge }
            }
        }

        // Phase 3: apply. Every PlanItem now has a definite op.
        for staleTemp in plan.staleTemps {
            try staleTemp.delete()
        }
        for (hash, data) in plan.objects {
            try store.write(data, hash: hash)
        }
        var fileResults: [FileResult] = []
        var entries: [Manifest.FileEntry] = []
        var reportEntries: [ConflictReport.Entry] = []
        for item in plan.items {
            try applyItem(item, root: path, fileResults: &fileResults, entries: &entries)
            if let entry = item.reportEntry {
                reportEntries.append(entry)
            }
        }

        // Manifest write happens AFTER the apply loop on purpose: the loop's
        // pruneEmptyParents can delete the `.genesis/` directory if a pruned
        // orphan leaves it empty, and this write recreates it. If you ever
        // reorder these blocks, pruneEmptyParents' explicit `.genesis/`
        // skip is what keeps the manifest dir safe — don't remove that either.
        let manifest = Manifest(genesisVersion: genesisVersion, options: context, files: entries)
        try manifest.write(to: Manifest.path(in: path, templateName: templateName))

        let reportPath = ConflictReport.path(in: path, templateName: templateName)
        var report: ConflictReport?
        if reportEntries.isEmpty {
            if reportPath.exists {
                try reportPath.delete()
            }
        } else {
            let newReport = ConflictReport(
                template: templateName,
                templatePath: templatePath?.absolute().string,
                genesisVersion: genesisVersion,
                options: context,
                conflicts: reportEntries
            )
            try newReport.write(to: reportPath)
            report = newReport
        }

        try pruneObjects(store: store, root: path)

        return WriteResult(
            files: fileResults,
            conflictReport: report,
            conflictReportPath: report == nil ? nil : reportPath
        )
    }

    /// Deletes objects that no manifest or conflict report in the destination
    /// refers to. Reads every template's manifest, since several templates can
    /// share one destination and one store.
    private func pruneObjects(store: ObjectStore, root: Path) throws {
        var keeping: Set<String> = []
        let manifestsDir = root + ".genesis/manifests"
        if manifestsDir.isDirectory {
            for path in try manifestsDir.children() where path.extension == "json" {
                if let manifest = try? Manifest.read(from: path) {
                    keeping.formUnion(manifest.files.map { $0.hash })
                }
            }
        }
        let conflictsDir = root + ".genesis/conflicts"
        if conflictsDir.isDirectory {
            for path in try conflictsDir.children() where path.extension == "json" {
                if let report = try? ConflictReport.read(from: path) {
                    for objectPath in report.conflicts.flatMap({ $0.objectPaths }) {
                        let components = Path(objectPath).components
                        if components.count >= 2 {
                            keeping.insert(components[components.count - 2] + components[components.count - 1])
                        }
                    }
                }
            }
        }
        try store.prune(keeping: keeping)
    }

    // MARK: - Plan model

    /// Internal plan structure. One entry per path the run touches; each
    /// entry's `op` is what the apply phase will execute. Conflicts hang off
    /// `pendingConflict` and get rewritten in place by `resolveConflicts`.
    fileprivate struct Plan {
        var items: [PlanItem] = []
        /// Paths we've already classified — used by the orphan pass to skip
        /// paths the copy-walk already accounted for (the orphan pass would
        /// otherwise double-count a user-edited file inside a copy dir).
        var handledPaths: Set<String> = []
        /// Contents to add to the object store, keyed by hash.
        var objects: [String: Data] = [:]
        /// Leftover `.<dirname>.genesis-tmp` staging paths from older versions
        /// or a crashed run, deleted in the apply phase.
        var staleTemps: [Path] = []

        mutating func append(_ item: PlanItem) {
            handledPaths.insert(item.relPath)
            items.append(item)
        }
    }

    fileprivate struct PlanItem {
        let absPath: Path
        let relPath: String
        var op: Op
        var resultState: FileResult.State?
        var manifestHash: String?
        var pruneParentsAfterDelete: Bool = false
        var pendingConflict: PendingConflict?
        /// Set when the resolved conflict is left for a resolver.
        var reportEntry: ConflictReport.Entry?

        enum Op {
            case writeString(String)
            case copyFile(from: Path)
            case mkdir
            case delete
            case noop
        }

        mutating func apply(_ outcome: Outcome) {
            op = outcome.op
            resultState = outcome.state
            manifestHash = outcome.manifestHash
            pruneParentsAfterDelete = outcome.pruneParents
        }
    }

    /// One way a conflict can end up.
    fileprivate struct Outcome {
        var op: PlanItem.Op
        var state: FileResult.State
        var manifestHash: String?
        var pruneParents: Bool = false
    }

    fileprivate enum Choice {
        case merge
        case overwrite
        case keep
    }

    /// Holds every way a conflict can be resolved. The item starts in the
    /// `keep` shape and `resolveConflicts` swaps in the chosen outcome.
    fileprivate struct PendingConflict {
        let conflict: Conflict
        /// Template wins.
        let overwrite: Outcome
        /// User wins. Carries the previous manifest hash forward so the file
        /// keeps its base for the next generation.
        let keep: Outcome
        /// Write conflict markers. Nil when no text merge is possible
        /// (binary content, orphans), in which case `.merge` keeps the
        /// user's version and records it in the report.
        let markers: Outcome?
        /// Recorded in the conflict report when resolved by merging.
        let reportEntry: ConflictReport.Entry
        /// Question shown to the user in `.prompt` mode.
        let prompt: String
    }

    // MARK: - Plan

    fileprivate struct Planner {
        let root: Path
        let previousEntries: [String: String]
        let store: ObjectStore
        let mergeEnabled: Bool

        private func objectPath(_ hash: String) -> String {
            return (try? relativePath(of: store.path(for: hash), to: root)) ?? store.path(for: hash).string
        }

        /// Plans a write of generated content (inline, rendered, or copied).
        /// Cases, comparing disk with the previous output (base) and the new
        /// output:
        /// - dest doesn't exist → `.created`
        /// - disk matches new → `.unchanged`
        /// - disk matches base → template-only change, safe overwrite (`.modified`)
        /// - new matches base → user-only change, keep it (`.unchanged`)
        /// - all three differ → 3-way merge: clean → `.merged`; overlapping,
        ///   binary, or no base → conflict (`userEdit`, or `collision` if
        ///   the file was never generated)
        func planContent(
            newData: Data,
            writeOp: PlanItem.Op,
            absPath: Path,
            relPath: String,
            source: String?,
            plan: inout Plan
        ) throws {
            let newHash = Hasher.sha256(newData)
            let newIsText = ObjectStore.isStorable(newData)
            if newIsText {
                plan.objects[newHash] = newData
            }

            guard absPath.exists else {
                plan.append(.init(
                    absPath: absPath,
                    relPath: relPath,
                    op: writeOp,
                    resultState: .created,
                    manifestHash: newHash
                ))
                return
            }

            let diskData: Data = (try? absPath.read()) ?? Data()
            let diskHash = Hasher.sha256(diskData)
            if diskHash == newHash {
                plan.append(.init(
                    absPath: absPath,
                    relPath: relPath,
                    op: .noop,
                    resultState: .unchanged,
                    manifestHash: newHash
                ))
                return
            }

            let previousHash = previousEntries[relPath]
            if let previousHash = previousHash, diskHash == previousHash {
                // Template-owned and unchanged since last gen — safe to rewrite.
                plan.append(.init(
                    absPath: absPath,
                    relPath: relPath,
                    op: writeOp,
                    resultState: .modified,
                    manifestHash: newHash
                ))
                return
            }

            if previousHash == newHash {
                // Only the user changed this file — the template output is the
                // same as last time, so there's nothing to bring in. Keep the
                // user's edits and carry the previous hash forward as the base.
                plan.append(.init(
                    absPath: absPath,
                    relPath: relPath,
                    op: .noop,
                    resultState: .unchanged,
                    manifestHash: newHash
                ))
                return
            }

            // Both sides changed (or the file was never generated).
            let reason: Conflict.Reason = previousHash != nil ? .userEdit : .collision
            let diskIsText = ObjectStore.isStorable(diskData)
            if diskIsText {
                plan.objects[diskHash] = diskData
            }
            let baseData = previousHash.flatMap { store.read($0) }

            var markers: Outcome?
            if mergeEnabled,
               newIsText, diskIsText,
               let ours = String(data: diskData, encoding: .utf8),
               let theirs = String(data: newData, encoding: .utf8) {
                let base = baseData.flatMap { String(data: $0, encoding: .utf8) }
                switch TextMerge.merge(ours: ours, base: base, theirs: theirs) {
                    case .clean(let merged):
                        plan.append(.init(
                            absPath: absPath,
                            relPath: relPath,
                            op: .writeString(merged),
                            resultState: .merged,
                            manifestHash: newHash
                        ))
                        return
                    case .conflicted(let text):
                        markers = Outcome(op: .writeString(text), state: .conflicted, manifestHash: newHash)
                }
            }

            let keep = Outcome(op: .noop, state: .skipped, manifestHash: previousHash)
            plan.append(.init(
                absPath: absPath,
                relPath: relPath,
                op: keep.op,
                resultState: keep.state,
                manifestHash: keep.manifestHash,
                pendingConflict: .init(
                    conflict: Conflict(path: Path(relPath), reason: reason),
                    overwrite: Outcome(op: writeOp, state: .modified, manifestHash: newHash),
                    keep: keep,
                    markers: markers,
                    reportEntry: ConflictReport.Entry(
                        path: relPath,
                        reason: reason,
                        status: markers != nil ? .conflictMarkers : .keptLocal,
                        source: source,
                        base: baseData != nil ? previousHash.map(objectPath) : nil,
                        ours: diskIsText ? objectPath(diskHash) : nil,
                        theirs: newIsText ? objectPath(newHash) : nil
                    ),
                    prompt: reason == .userEdit
                        ? "\(absPath) has been modified since last generation."
                        : "\(absPath) exists but wasn't previously generated."
                )
            ))
        }

        func planCopy(
            source: Path,
            destination: Path,
            manifestPath: Path,
            templateSource: String?,
            plan: inout Plan
        ) throws {
            if source.isFile {
                try planCopyFile(
                    source: source,
                    destination: destination,
                    relPath: manifestPath.string,
                    templateSource: templateSource,
                    plan: &plan
                )
                return
            }

            let staleTemp = destination.parent() + ".\(destination.lastComponent).genesis-tmp"
            if staleTemp.exists {
                plan.staleTemps.append(staleTemp)
            }

            for sourceChild in try source.recursiveChildren() {
                let relativeToSource = try relativePath(of: sourceChild, to: source)
                let destChild = destination + Path(relativeToSource)
                if sourceChild.isDirectory {
                    plan.append(.init(
                        absPath: destChild,
                        relPath: try relativePath(of: destChild, to: root),
                        op: .mkdir,
                        resultState: nil // directories inside copy dirs are bookkeeping only
                    ))
                    continue
                }
                guard sourceChild.isFile else { continue }
                try planCopyFile(
                    source: sourceChild,
                    destination: destChild,
                    relPath: try relativePath(of: destChild, to: root),
                    templateSource: templateSource.map { $0 + "/" + relativeToSource },
                    plan: &plan
                )
            }

            // The destination directory itself needs to exist even if source had
            // no children — schedule an mkdir for it (no-op if already there).
            let destinationRelPath = try relativePath(of: destination, to: root)
            if !plan.handledPaths.contains(where: { $0.hasPrefix(destinationRelPath + "/") }) {
                plan.items.append(.init(
                    absPath: destination,
                    relPath: destinationRelPath,
                    op: .mkdir,
                    resultState: nil
                ))
            }
        }

        private func planCopyFile(
            source: Path,
            destination: Path,
            relPath: String,
            templateSource: String?,
            plan: inout Plan
        ) throws {
            let data: Data = try source.read()
            try planContent(
                newData: data,
                writeOp: .copyFile(from: source),
                absPath: destination,
                relPath: relPath,
                source: templateSource,
                plan: &plan
            )
        }

        func planOrphans(previous: Manifest, plan: inout Plan) throws {
            let orphans = previous.files.filter { !plan.handledPaths.contains($0.path) }
            for orphan in orphans {
                let absPath = root + Path(orphan.path)
                guard absPath.exists else { continue }
                let diskData: Data = (try? absPath.read()) ?? Data()
                let diskHash = Hasher.sha256(diskData)

                if diskHash == orphan.hash {
                    // Clean orphan — template-owned, no user changes. Always safe
                    // to delete; not a conflict.
                    plan.append(.init(
                        absPath: absPath,
                        relPath: orphan.path,
                        op: .delete,
                        resultState: .removed,
                        manifestHash: nil,
                        pruneParentsAfterDelete: true
                    ))
                    continue
                }

                // Diverged orphan — user has edited a file the template wants to
                // remove. Conflict.
                let diskIsText = ObjectStore.isStorable(diskData)
                if diskIsText {
                    plan.objects[diskHash] = diskData
                }
                let keep = Outcome(op: .noop, state: .keptOrphan, manifestHash: nil)
                plan.append(.init(
                    absPath: absPath,
                    relPath: orphan.path,
                    op: keep.op,
                    resultState: keep.state,
                    manifestHash: nil,
                    pendingConflict: .init(
                        conflict: Conflict(path: Path(orphan.path), reason: .divergedOrphan),
                        overwrite: Outcome(op: .delete, state: .removed, manifestHash: nil, pruneParents: true),
                        keep: keep,
                        markers: nil,
                        reportEntry: ConflictReport.Entry(
                            path: orphan.path,
                            reason: .divergedOrphan,
                            status: .keptLocal,
                            base: store.read(orphan.hash) != nil ? objectPath(orphan.hash) : nil,
                            ours: diskIsText ? objectPath(diskHash) : nil
                        ),
                        prompt: "\(absPath) is no longer in the template but you've modified it."
                    )
                ))
            }
        }
    }

    // MARK: - Resolve

    private func resolveConflicts(plan: inout Plan, choose: (PendingConflict) -> Choice) {
        for index in plan.items.indices {
            guard let pending = plan.items[index].pendingConflict else { continue }
            switch choose(pending) {
                case .overwrite:
                    plan.items[index].apply(pending.overwrite)
                case .keep:
                    plan.items[index].apply(pending.keep)
                case .merge:
                    // No text merge possible → keep the user's version, but
                    // still record it so a resolver can deal with it.
                    plan.items[index].apply(pending.markers ?? pending.keep)
                    plan.items[index].reportEntry = pending.reportEntry
            }
            plan.items[index].pendingConflict = nil
        }
    }

    // MARK: - Apply

    private func applyItem(
        _ item: PlanItem,
        root: Path,
        fileResults: inout [FileResult],
        entries: inout [Manifest.FileEntry]
    ) throws {
        switch item.op {
            case .writeString(let contents):
                try item.absPath.parent().mkpath()
                try item.absPath.write(contents)
            case .copyFile(let source):
                try atomicallyCopyFile(from: source, to: item.absPath)
            case .mkdir:
                try item.absPath.mkpath()
            case .delete:
                try item.absPath.delete()
                if item.pruneParentsAfterDelete {
                    pruneEmptyParents(of: item.absPath, stopAt: root)
                }
            case .noop:
                break
        }
        if let state = item.resultState {
            fileResults.append(FileResult(path: Path(item.relPath), state: state))
        }
        if let hash = item.manifestHash {
            entries.append(Manifest.FileEntry(path: item.relPath, hash: hash))
        }
    }

    // MARK: - File helpers

    /// Atomic file-level copy: stage next to the destination, then swap. If
    /// the copy fails partway, the existing destination is still intact.
    private func atomicallyCopyFile(from source: Path, to destination: Path) throws {
        try destination.parent().mkpath()
        let tempPath = try makeTempPath(next: destination)
        try source.copy(tempPath)
        if destination.exists {
            try destination.delete()
        }
        try tempPath.move(destination)
    }

    /// Produces a sibling path usable as a staging location for atomic copies.
    /// Deletes any stale temp left over from a previous interrupted run.
    private func makeTempPath(next destination: Path) throws -> Path {
        let temp = destination.parent() + ".\(destination.lastComponent).genesis-tmp"
        if temp.exists {
            try temp.delete()
        }
        return temp
    }

    private func pruneEmptyParents(of file: Path, stopAt root: Path) {
        let rootString = root.absolute().string
        let rootPrefix = rootString.hasSuffix("/") ? rootString : rootString + "/"
        let genesisPrefix = rootPrefix + ".genesis"
        var dir = file.parent()
        while dir.absolute().string.hasPrefix(rootPrefix) {
            // Never prune anything under .genesis/ — the manifest lives there
            // and the directory is recreated on every write, but be explicit
            // so this doesn't rely solely on call ordering in writeFiles.
            let dirString = dir.absolute().string
            if dirString == genesisPrefix || dirString.hasPrefix(genesisPrefix + "/") {
                return
            }
            guard dir.exists, (try? dir.children().isEmpty) == true else { return }
            try? dir.delete()
            dir = dir.parent()
        }
    }
}

private func relativePath(of path: Path, to root: Path) throws -> String {
    let absolute = path.absolute().string
    let rootPrefix = root.absolute().string.hasSuffix("/")
        ? root.absolute().string
        : root.absolute().string + "/"
    if absolute.hasPrefix(rootPrefix) {
        return String(absolute.dropFirst(rootPrefix.count))
    }
    throw GeneratorError.pathOutsideRoot(path: path, root: root)
}

public struct GeneratedFile: Equatable, CustomStringConvertible {
    public let path: Path
    public let contents: Contents
    /// The template file (or copy source) this was produced from, relative to
    /// the template's directory. Nil for inline `contents:` and directories.
    /// Not part of equality.
    public let source: String?

    public enum Contents: Equatable {
        case file(String)
        case directory
        case copy(Path)
    }

    public init(path: Path, contents: Contents, source: String? = nil) {
        self.path = path
        self.contents = contents
        self.source = source
    }

    public static func == (lhs: GeneratedFile, rhs: GeneratedFile) -> Bool {
        return lhs.path == rhs.path && lhs.contents == rhs.contents
    }

    public var description: String {
        return path.string
    }
}
