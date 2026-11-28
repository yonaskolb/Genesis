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
    var askAll = false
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

    /// - Parameter askAll: when interactive, also ask options that have a `value`, offering it as the default answer.
    ///   Otherwise a `value` is used without asking.
    public func generate(context: Context, interactive: Bool, askAll: Bool = false) throws -> GenerationResult {
        self.interactive = interactive
        self.askAll = askAll
        answers = []
        var context: Context = context
        let generatedFiles = try generateSection(template.section, templateDirectory: template.path.parent(), context: &context)
        return GenerationResult(
            templateName: template.name,
            templatePath: template.path,
            track: template.section.track,
            files: generatedFiles,
            context: context,
            answers: answers
        )
    }

    fileprivate func getOptionValue(_ option: Option, context: inout Context) throws {
        if let include = option.include, try !evaluate(include, context: context) {
            // excluded options are never asked and don't keep a passed value
            context[option.name] = nil
            return
        }

        defer {
            switch option.type {
            case .array:
                // split string into array
                if let value = context[option.name] as? String, option.options == nil {
                    context[option.name] = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                }
            case .boolean:
                // strings from defaults, env or --options become real Bools, as "false" is truthy in Stencil
                if let value = context[option.name] as? String, let bool = Bool(input: value) {
                    context[option.name] = bool
                }
            default:
                break
            }
        }

        if context[option.name] != nil {
            // found existing option
            return
        }

        let defaultValue = try option.value.map { try replaceString($0, context: context) }
        if let defaultValue = defaultValue, !(interactive && askAll) {
            // found default option
            context[option.name] = defaultValue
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
        // the prompt shows the default, which an empty answer accepts
        let prompt = defaultValue.map { "\(question) [\($0)]" } ?? question
        func readLine() -> String {
            let input = Input.readLine(prompt: prompt)
            return input.isEmpty ? defaultValue ?? input : input
        }

        switch option.type {
        case .choice: context[option.name] = Input.readOption(options: option.choices, prompt: prompt, defaultValue: defaultValue)
        case .string: context[option.name] = readLine()
        case .boolean: context[option.name] = Input.readBool(prompt: prompt, defaultValue: defaultValue.flatMap(Bool.init(input:)))
        case .array:
            if let options = option.options {
                if let defaultValue = defaultValue {
                    // a default for an array of child options can't be offered as an answer
                    context[option.name] = defaultValue
                    return
                }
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
                context[option.name] = readLine()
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

    /// Evaluates an `include` expression: a Stencil `if` condition without the braces.
    func evaluate(_ condition: String, context: Context) throws -> Bool {
        try replaceString("{% if \(condition) %}true{% endif %}", context: context) == "true"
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

            if let include = file.include, try !evaluate(include, context: context) {
                return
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
            // The unrendered path plus its source stays the same when an
            // option changes the rendered path, which is how renames are found.
            let origin = file.type == .directory ? nil : "\(file.path) <- \(source ?? "contents")"
            let generatedFile = GeneratedFile(path: Path(replacedPath), contents: contents, source: source, origin: origin)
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
    /// The template's `track` setting; the default for `writeFiles`.
    public let track: Bool
    public let files: [GeneratedFile]
    public let context: Context
    public let answers: [Answer]

    public init(
        templateName: String,
        templatePath: Path? = nil,
        track: Bool = false,
        files: [GeneratedFile],
        context: Context,
        answers: [Answer]
    ) {
        self.templateName = templateName
        self.templatePath = templatePath
        self.track = track
        self.files = files
        self.context = context
        self.answers = answers
    }

    /// Writes the generated files to disk and updates the manifest, the
    /// base mirror and the conflict report.
    ///
    /// Internally this runs in three phases — plan (read-only scan, including
    /// 3-way merges against the base mirror; also exposed as `plan(...)`), resolve (apply `onConflict`
    /// policy to any remaining divergences), apply (perform writes and
    /// deletes). The split exists so `.error` mode can throw before any disk
    /// mutation, and so `.prompt` can ask all questions up front rather than
    /// mid-write.
    ///
    /// - Parameter track: whether to record this generation in `.genesis/`
    ///   (manifest + base mirror) so later runs can merge and prune. Nil uses
    ///   the template's `track` setting. Untracked runs ignore any existing
    ///   manifest, never prune, and treat existing differing files as
    ///   collisions; only a conflict report (and its base/ours/theirs copies) is
    ///   written, and only when there are conflicts.
    @discardableResult
    public func writeFiles(
        path: Path,
        genesisVersion: String = "unknown",
        onConflict: ConflictResolution = .merge,
        track: Bool? = nil
    ) throws -> WriteResult {
        let track = track ?? self.track
        let made = try makePlan(path: path, onConflict: onConflict, track: track)
        var plan = made.0
        let store = made.1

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
        let reportEntries = plan.items.compactMap { $0.reportEntry }
        var fileResults: [FileResult] = []
        var entries: [Manifest.FileEntry] = []
        for item in plan.items {
            try applyItem(item, root: path, fileResults: &fileResults, entries: &entries)
        }

        // Manifest write happens AFTER the apply loop on purpose: the loop's
        // pruneEmptyParents can delete the `.genesis/` directory if a pruned
        // orphan leaves it empty, and this write recreates it. If you ever
        // reorder these blocks, pruneEmptyParents' explicit `.genesis/`
        // skip is what keeps the manifest dir safe — don't remove that either.
        if track {
            let manifest = Manifest(genesisVersion: genesisVersion, options: context, files: entries)
            try manifest.write(to: Manifest.path(in: path, templateName: templateName))
            try store.sync(entries: manifest.files, contents: plan.contents)
            try GenesisDirectory.writeGitignore(in: path)
        }

        // The report and its copies are rebuilt from scratch every run.
        let reportPath = ConflictReport.path(in: path, templateName: templateName)
        let copiesRoot = ConflictReport.copiesDirectory(in: path, templateName: templateName)
        if copiesRoot.exists {
            try copiesRoot.delete()
        }
        var report: ConflictReport?
        if reportEntries.isEmpty {
            if reportPath.exists {
                try reportPath.delete()
            }
        } else {
            for item in plan.items where item.reportEntry != nil {
                for (copyPath, data) in item.reportCopies {
                    let absCopyPath = path + copyPath
                    try absCopyPath.parent().mkpath()
                    try absCopyPath.write(data)
                }
            }
            try GenesisDirectory.writeGitignore(in: path)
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

        try GenesisDirectory.cleanUp(in: path)

        return WriteResult(
            files: fileResults,
            conflictReport: report,
            conflictReportPath: report == nil ? nil : reportPath
        )
    }

    /// Phase 1: a read-only walk that classifies every path into a PlanItem,
    /// runs merges and records conflicts. Nothing is written.
    fileprivate func makePlan(path: Path, onConflict: ConflictResolution, track: Bool) throws -> (Plan, BaseStore) {
        let previousManifest = track
            ? try Manifest.read(from: Manifest.path(in: path, templateName: templateName))
            : nil
        // Flatten previous manifest entries into a path→hash dict for O(1)
        // lookup during the per-file three-way compare.
        let previousEntries: [String: String] = previousManifest
            .map { Dictionary(uniqueKeysWithValues: $0.files.map { ($0.path, $0.hash) }) }
            ?? [:]
        let store = BaseStore(destination: path, templateName: templateName)
        let planner = Planner(
            root: path,
            previousEntries: previousEntries,
            store: store,
            copiesRoot: ConflictReport.copiesDirectory(in: path, templateName: templateName),
            mergeEnabled: onConflict != .overwrite
        )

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
                        origin: file.origin,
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
                        origin: file.origin,
                        plan: &plan
                    )
            }
        }
        if let previous = previousManifest {
            if onConflict != .overwrite {
                try planner.planRenames(previous: previous, plan: &plan)
            }
            try planner.planOrphans(previous: previous, plan: &plan)
        }

        plan.previousEntries = previousEntries
        return (plan, store)
    }

    /// What `writeFiles` would do, without writing anything: one entry per
    /// file, with its current, proposed and base contents. Conflicts are
    /// resolved as `onConflict` would, except `.prompt` and `.error`, which
    /// are shown as `.merge` would write them (with conflict markers).
    public func plan(
        path: Path,
        onConflict: ConflictResolution = .merge,
        track: Bool? = nil
    ) throws -> [PlannedChange] {
        let track = track ?? self.track
        let made = try makePlan(path: path, onConflict: onConflict, track: track)
        var plan = made.0
        let store = made.1
        switch onConflict {
            case .overwrite: resolveConflicts(plan: &plan) { _ in .overwrite }
            case .keep: resolveConflicts(plan: &plan) { _ in .keep }
            case .merge, .prompt, .error: resolveConflicts(plan: &plan) { _ in .merge }
        }

        func base(_ relPath: String) -> Data? {
            return plan.previousEntries[relPath].flatMap { store.read(relPath, hash: $0) }
        }

        var changes: [PlannedChange] = []
        for item in plan.items {
            guard let state = item.resultState else { continue }
            if case .mkdir = item.op { continue }
            let current: Data? = item.absPath.isFile ? try? item.absPath.read() : nil
            let proposed: Data?
            switch item.op {
                case .writeString(let string): proposed = Data(string.utf8)
                case .copyFile(let source): proposed = try? source.read()
                case .delete: proposed = nil
                case .noop: proposed = state == .keptOrphan || state == .skipped || state == .unchanged ? current : nil
                case .mkdir: continue
            }
            let previousPath = item.renamedFrom ?? item.keptPrevious
            changes.append(PlannedChange(
                path: Path(item.relPath),
                state: state,
                previousPath: item.renamedFrom.map { Path($0) },
                current: current,
                previousCurrent: previousPath.flatMap { try? (path + $0).read() },
                proposed: proposed,
                base: base(previousPath ?? item.relPath),
                templateOutput: state == .removed || state == .keptOrphan ? nil : item.newData
            ))
        }
        return changes.sorted { $0.path.string < $1.path.string }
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
        /// Text content of new template output, keyed by hash, used to
        /// update the base mirror after applying.
        var contents: [String: Data] = [:]
        /// path → hash from the previous manifest.
        var previousEntries: [String: String] = [:]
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
        /// base/ours/theirs copies for the report, keyed by path relative to
        /// the destination.
        var reportCopies: [String: Data] = [:]
        /// Recorded in the manifest so later runs can match renames.
        var origin: String?
        /// New template output (text only), for renames and `plan()`.
        var newData: Data?
        /// Set when this item is a rename: the old path, deleted after the
        /// new one is written.
        var renamedFrom: String?
        /// For a rename resolved as "keep": the old path left in place.
        var keptPrevious: String?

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
            if let rename = outcome.rename {
                renamedFrom = rename.deletesPrevious ? rename.previous : nil
                keptPrevious = rename.deletesPrevious ? nil : rename.previous
            }
        }
    }

    /// One way a conflict can end up.
    fileprivate struct Outcome {
        var op: PlanItem.Op
        var state: FileResult.State
        var manifestHash: String?
        var pruneParents: Bool = false
        /// For conflicted renames: whether this outcome deletes the old path.
        var rename: (previous: String, deletesPrevious: Bool)?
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
        let reportCopies: [String: Data]
        /// Question shown to the user in `.prompt` mode.
        let prompt: String
    }

    // MARK: - Plan

    fileprivate struct Planner {
        let root: Path
        let previousEntries: [String: String]
        let store: BaseStore
        let copiesRoot: Path
        let mergeEnabled: Bool

        /// Builds the report's base/ours/theirs references and the copies to
        /// write for them, at `.genesis/conflicts/{template}/{kind}/<path>`.
        private func copies(
            relPath: String,
            base: Data?,
            ours: Data?,
            theirs: Data?
        ) -> (paths: (base: String?, ours: String?, theirs: String?), files: [String: Data]) {
            var files: [String: Data] = [:]
            func add(_ kind: String, _ data: Data?) -> String? {
                guard let data = data, BaseStore.isStorable(data) else { return nil }
                let copyPath = copiesRoot + kind + relPath
                let rel = (try? relativePath(of: copyPath, to: root)) ?? copyPath.string
                files[rel] = data
                return rel
            }
            let paths = (add("base", base), add("ours", ours), add("theirs", theirs))
            return (paths, files)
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
            origin: String?,
            plan: inout Plan
        ) throws {
            let newHash = Hasher.sha256(newData)
            defer {
                if let index = plan.items.indices.last, plan.items[index].relPath == relPath {
                    plan.items[index].origin = origin
                    if plan.items[index].newData == nil, BaseStore.isStorable(newData) {
                        plan.items[index].newData = newData
                    }
                }
            }
            let newIsText = BaseStore.isStorable(newData)
            if newIsText {
                plan.contents[newHash] = newData
            }

            guard absPath.exists else {
                plan.append(.init(
                    absPath: absPath,
                    relPath: relPath,
                    op: writeOp,
                    resultState: .created,
                    manifestHash: newHash,
                    newData: newIsText ? newData : nil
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
            let diskIsText = BaseStore.isStorable(diskData)
            let baseData = previousHash.flatMap { store.read(relPath, hash: $0) }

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
            let copies = self.copies(relPath: relPath, base: baseData, ours: diskData, theirs: newData)
            plan.append(.init(
                absPath: absPath,
                relPath: relPath,
                op: keep.op,
                resultState: keep.state,
                manifestHash: keep.manifestHash,
                pendingConflict: PendingConflict(
                    conflict: Conflict(path: Path(relPath), reason: reason),
                    overwrite: Outcome(op: writeOp, state: .modified, manifestHash: newHash),
                    keep: keep,
                    markers: markers,
                    reportEntry: ConflictReport.Entry(
                        path: relPath,
                        reason: reason,
                        status: markers != nil ? .conflictMarkers : .keptLocal,
                        source: source,
                        base: copies.paths.base,
                        ours: copies.paths.ours,
                        theirs: copies.paths.theirs
                    ),
                    reportCopies: copies.files,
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
            origin: String?,
            plan: inout Plan
        ) throws {
            if source.isFile {
                try planCopyFile(
                    source: source,
                    destination: destination,
                    relPath: manifestPath.string,
                    templateSource: templateSource,
                    origin: origin,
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
                    origin: origin.map { $0 + "/" + relativeToSource },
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
            origin: String?,
            plan: inout Plan
        ) throws {
            let data: Data = try source.read()
            try planContent(
                newData: data,
                writeOp: .copyFile(from: source),
                absPath: destination,
                relPath: relPath,
                source: templateSource,
                origin: origin,
                plan: &plan
            )
        }

        /// Matches files a template entry produced last time at one path and
        /// now produces at another (an option it's rendered from changed), so
        /// local edits follow the file instead of being stranded in an orphan.
        ///
        /// Only unambiguous pairs are matched: exactly one old path that's no
        /// longer generated and exactly one newly created path share an
        /// origin. Anything else falls through to the normal created + orphan
        /// handling.
        func planRenames(previous: Manifest, plan: inout Plan) throws {
            let oldByOrigin = Dictionary(
                grouping: previous.files.filter { $0.origin != nil && !plan.handledPaths.contains($0.path) },
                by: { $0.origin! }
            )
            let createdByOrigin = Dictionary(
                grouping: plan.items.indices.filter {
                    plan.items[$0].resultState == .created && plan.items[$0].origin != nil && plan.items[$0].pendingConflict == nil
                },
                by: { plan.items[$0].origin! }
            )

            for (origin, indices) in createdByOrigin where indices.count == 1 {
                guard let olds = oldByOrigin[origin], olds.count == 1 else { continue }
                let old = olds[0]
                let oldAbsPath = root + old.path
                guard oldAbsPath.isFile else { continue }
                let index = indices[0]
                let item = plan.items[index]
                let diskData: Data = (try? oldAbsPath.read()) ?? Data()

                if Hasher.sha256(diskData) == old.hash {
                    // Not edited: write the new path, delete the old one.
                    plan.items[index].resultState = .renamed
                    plan.items[index].renamedFrom = old.path
                    plan.handledPaths.insert(old.path)
                    continue
                }

                // Edited: merge the user's changes into the renamed file.
                guard let newData = item.newData,
                      BaseStore.isStorable(diskData),
                      let ours = String(data: diskData, encoding: .utf8),
                      let theirs = String(data: newData, encoding: .utf8)
                else { continue }
                plan.handledPaths.insert(old.path)
                let baseData = store.read(old.path, hash: old.hash)
                let base = baseData.flatMap { String(data: $0, encoding: .utf8) }

                switch TextMerge.merge(ours: ours, base: base, theirs: theirs) {
                    case .clean(let merged):
                        plan.items[index].op = .writeString(merged)
                        plan.items[index].resultState = .renamed
                        plan.items[index].renamedFrom = old.path
                    case .conflicted(let text):
                        let newHash = item.manifestHash
                        let keep = Outcome(
                            op: item.op,
                            state: .created,
                            manifestHash: newHash,
                            rename: (old.path, false)
                        )
                        let copies = self.copies(relPath: item.relPath, base: baseData, ours: diskData, theirs: newData)
                        var entry = ConflictReport.Entry(
                            path: item.relPath,
                            reason: .userEdit,
                            status: .conflictMarkers,
                            source: nil,
                            base: copies.paths.base,
                            ours: copies.paths.ours,
                            theirs: copies.paths.theirs
                        )
                        entry.previousPath = old.path
                        plan.items[index].apply(keep)
                        plan.items[index].pendingConflict = PendingConflict(
                            conflict: Conflict(path: Path(item.relPath), reason: .userEdit),
                            overwrite: Outcome(op: item.op, state: .renamed, manifestHash: newHash, rename: (old.path, true)),
                            keep: keep,
                            markers: Outcome(op: .writeString(text), state: .conflicted, manifestHash: newHash, rename: (old.path, true)),
                            reportEntry: entry,
                            reportCopies: copies.files,
                            prompt: "\(old.path) was moved to \(item.relPath) by the template, and you've edited it."
                        )
                }
            }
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
                let copies = self.copies(
                    relPath: orphan.path,
                    base: store.read(orphan.path, hash: orphan.hash),
                    ours: diskData,
                    theirs: nil
                )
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
                            base: copies.paths.base,
                            ours: copies.paths.ours
                        ),
                        reportCopies: copies.files,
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
                    plan.items[index].reportCopies = pending.reportCopies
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
        if let previous = item.renamedFrom {
            let previousPath = root + previous
            if previousPath.exists {
                try previousPath.delete()
                pruneEmptyParents(of: previousPath, stopAt: root)
            }
        }
        if let state = item.resultState {
            fileResults.append(FileResult(
                path: Path(item.relPath),
                state: state,
                previousPath: item.renamedFrom.map { Path($0) }
            ))
        }
        if let kept = item.keptPrevious {
            fileResults.append(FileResult(path: Path(kept), state: .keptOrphan))
        }
        if let hash = item.manifestHash {
            entries.append(Manifest.FileEntry(path: item.relPath, hash: hash, origin: item.origin))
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
    /// Identifies which template entry produced this file regardless of the
    /// options used: its unrendered `path` and source. Recorded in the
    /// manifest to match renamed files. Not part of equality.
    public let origin: String?

    public enum Contents: Equatable {
        case file(String)
        case directory
        case copy(Path)
    }

    public init(path: Path, contents: Contents, source: String? = nil, origin: String? = nil) {
        self.path = path
        self.contents = contents
        self.source = source
        self.origin = origin
    }

    public static func == (lhs: GeneratedFile, rhs: GeneratedFile) -> Bool {
        return lhs.path == rhs.path && lhs.contents == rhs.contents
    }

    public var description: String {
        return path.string
    }
}
