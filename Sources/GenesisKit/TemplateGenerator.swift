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
            switch file.type {
                case let .template(path):
                    let string = try environment.renderTemplate(name: path, context: context)
                    contents = GeneratedFile.Contents.file(string)
                case let .contents(string):
                    let string = try replaceString(string, context: context)
                    contents = .file(string)
                case .directory:
                    contents = .directory
                case .copy(let path):
                    contents = .copy(templateDirectory + path)
            }
            let generatedFile = GeneratedFile(path: Path(replacedPath), contents: contents)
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
    public let files: [GeneratedFile]
    public let context: Context
    public let answers: [Answer]

    public init(
        templateName: String,
        files: [GeneratedFile],
        context: Context,
        answers: [Answer]
    ) {
        self.templateName = templateName
        self.files = files
        self.context = context
        self.answers = answers
    }

    /// Writes the generated files to disk and updates the manifest.
    ///
    /// Internally this runs in three phases — plan (read-only scan), resolve
    /// (apply `onConflict` policy to any divergences), apply (perform writes
    /// and deletes). The split exists so `.error` mode can throw before any
    /// disk mutation, and so `.prompt` can ask all questions up front rather
    /// than mid-write. There's no public `plan()` method yet — kept private
    /// until we have a use case (e.g. dry-run) that needs it.
    @discardableResult
    public func writeFiles(
        path: Path,
        genesisVersion: String = "unknown",
        onConflict: ConflictResolution = .prompt
    ) throws -> WriteResult {
        let previousManifest = try Manifest.read(from: Manifest.path(in: path, templateName: templateName))
        // Flatten previous manifest entries into a path→hash dict for O(1)
        // lookup during the per-file three-way compare in `planCopy`.
        let previousEntries: [String: String] = previousManifest
            .map { Dictionary(uniqueKeysWithValues: $0.files.map { ($0.path, $0.hash) }) }
            ?? [:]

        // Phase 1: plan — read-only walk that classifies every path into a
        // PlanItem and records any conflicts. No disk writes here.
        var plan = Plan()
        for file in files {
            let absPath = path + file.path
            switch file.contents {
                case .file(let contents):
                    try planFileWrite(
                        contents: contents,
                        absPath: absPath,
                        relPath: file.path.string,
                        previousEntries: previousEntries,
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
                    try planCopy(
                        source: sourcePath,
                        destination: absPath,
                        manifestPath: file.path,
                        root: path,
                        previousEntries: previousEntries,
                        plan: &plan
                    )
            }
        }
        if let previous = previousManifest {
            try planOrphans(previous: previous, root: path, plan: &plan)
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
                    try resolveConflicts(plan: &plan, prompting: true, overwriteAll: false)
                case .overwrite:
                    try resolveConflicts(plan: &plan, prompting: false, overwriteAll: true)
                case .keep:
                    try resolveConflicts(plan: &plan, prompting: false, overwriteAll: false)
            }
        }

        // Phase 3: apply. Every PlanItem now has a definite op.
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
        let manifest = Manifest(genesisVersion: genesisVersion, options: context, files: entries)
        try manifest.write(to: Manifest.path(in: path, templateName: templateName))

        return WriteResult(files: fileResults)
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

        enum Op {
            case writeString(String)
            case copyFile(from: Path)
            case mkdir
            case delete
            case noop
        }
    }

    /// Holds enough information to enact either side of a conflict — if the
    /// policy resolves to "overwrite" we apply `overwriteOp` and friends; if
    /// it resolves to "keep" the item stays at its default `.noop` /
    /// `.keptOrphan` shape (which is how the planner constructs it).
    fileprivate struct PendingConflict {
        let conflict: Conflict
        let overwriteOp: PlanItem.Op
        let overwriteHash: String?
        let overwriteState: FileResult.State
        let overwritePruneParents: Bool
        /// Question shown to the user in `.prompt` mode. Different wording for
        /// each conflict reason makes the prompts feel less generic.
        let prompt: String
    }

    // MARK: - Plan: top-level .file

    /// Plans a top-level `.file` write. Cases:
    /// - dest doesn't exist → `.created`
    /// - dest exists, content matches new → `.unchanged`
    /// - dest exists, content matches previous manifest entry → safe overwrite (`.modified`)
    /// - dest exists, content matches neither → conflict (`userEdit` if there
    ///   was a previous entry, `collision` if not)
    private func planFileWrite(
        contents: String,
        absPath: Path,
        relPath: String,
        previousEntries: [String: String],
        plan: inout Plan
    ) throws {
        let newHash = Hasher.sha256(contents)

        guard absPath.exists else {
            plan.append(.init(
                absPath: absPath,
                relPath: relPath,
                op: .writeString(contents),
                resultState: .created,
                manifestHash: newHash
            ))
            return
        }

        let diskHash = (try? Hasher.sha256(file: absPath)) ?? ""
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
                op: .writeString(contents),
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

        // User has diverged from the previous template output (or there's no
        // previous output and they had something here already). Conflict.
        let reason: Conflict.Reason = previousHash != nil ? .userEdit : .collision
        plan.append(.init(
            absPath: absPath,
            relPath: relPath,
            op: .noop,
            resultState: .keptOrphan,
            manifestHash: nil,
            pendingConflict: .init(
                conflict: Conflict(path: Path(relPath), reason: reason),
                overwriteOp: .writeString(contents),
                overwriteHash: newHash,
                overwriteState: .modified,
                overwritePruneParents: false,
                prompt: reason == .userEdit
                    ? "\(absPath) has been modified since last generation. Overwrite?"
                    : "\(absPath) exists but wasn't previously generated. Overwrite?"
            )
        ))
    }

    // MARK: - Plan: copy

    private func planCopy(
        source: Path,
        destination: Path,
        manifestPath: Path,
        root: Path,
        previousEntries: [String: String],
        plan: inout Plan
    ) throws {
        if source.isFile {
            try planCopyFile(
                source: source,
                destination: destination,
                relPath: manifestPath.string,
                previousEntries: previousEntries,
                plan: &plan
            )
            return
        }

        // Defensive: clear stale `.<dirname>.genesis-tmp` from an older
        // version that used dir-level staging or a crashed prior run.
        _ = try makeTempPath(next: destination)

        // Recording the destination dir as handled keeps it from looking like
        // an orphan if it's somehow tracked (it isn't — directories aren't in
        // the manifest — but defensive).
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
            let relativeToRoot = try relativePath(of: destChild, to: root)
            try planCopyFile(
                source: sourceChild,
                destination: destChild,
                relPath: relativeToRoot,
                previousEntries: previousEntries,
                plan: &plan
            )
        }

        // The destination directory itself needs to exist even if source had
        // no children — schedule an mkdir for it (no-op if already there).
        if !plan.handledPaths.contains(where: { $0.hasPrefix(try! relativePath(of: destination, to: root) + "/") }) {
            plan.items.append(.init(
                absPath: destination,
                relPath: try relativePath(of: destination, to: root),
                op: .mkdir,
                resultState: nil
            ))
        }
    }

    /// Plans a single file copy with the same three-way compare as `.file`:
    /// see `planFileWrite` for the case table — this is the same shape with
    /// `copyFile` instead of `writeString`.
    private func planCopyFile(
        source: Path,
        destination: Path,
        relPath: String,
        previousEntries: [String: String],
        plan: inout Plan
    ) throws {
        let newHash = try Hasher.sha256(file: source)

        guard destination.exists else {
            plan.append(.init(
                absPath: destination,
                relPath: relPath,
                op: .copyFile(from: source),
                resultState: .created,
                manifestHash: newHash
            ))
            return
        }

        let diskHash = (try? Hasher.sha256(file: destination)) ?? ""
        if diskHash == newHash {
            // Source happens to match disk byte-for-byte — no write needed.
            plan.append(.init(
                absPath: destination,
                relPath: relPath,
                op: .noop,
                resultState: .unchanged,
                manifestHash: newHash
            ))
            return
        }

        let previousHash = previousEntries[relPath]
        if let previousHash = previousHash, diskHash == previousHash {
            plan.append(.init(
                absPath: destination,
                relPath: relPath,
                op: .copyFile(from: source),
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
                absPath: destination,
                relPath: relPath,
                op: .noop,
                resultState: .unchanged,
                manifestHash: newHash
            ))
            return
        }

        let reason: Conflict.Reason = previousHash != nil ? .userEdit : .collision
        plan.append(.init(
            absPath: destination,
            relPath: relPath,
            op: .noop,
            resultState: .keptOrphan,
            manifestHash: nil,
            pendingConflict: .init(
                conflict: Conflict(path: Path(relPath), reason: reason),
                overwriteOp: .copyFile(from: source),
                overwriteHash: newHash,
                overwriteState: .modified,
                overwritePruneParents: false,
                prompt: reason == .userEdit
                    ? "\(destination) has been modified since last generation. Overwrite?"
                    : "\(destination) exists but wasn't previously generated. Overwrite?"
            )
        ))
    }

    // MARK: - Plan: orphans

    private func planOrphans(previous: Manifest, root: Path, plan: inout Plan) throws {
        let orphans = previous.files.filter { !plan.handledPaths.contains($0.path) }
        for orphan in orphans {
            let absPath = root + Path(orphan.path)
            guard absPath.exists else { continue }
            let currentHash = (try? Hasher.sha256(file: absPath)) ?? ""

            if currentHash == orphan.hash {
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
            plan.append(.init(
                absPath: absPath,
                relPath: orphan.path,
                op: .noop,
                resultState: .keptOrphan,
                manifestHash: nil,
                pendingConflict: .init(
                    conflict: Conflict(path: Path(orphan.path), reason: .divergedOrphan),
                    overwriteOp: .delete,
                    overwriteHash: nil,
                    overwriteState: .removed,
                    overwritePruneParents: true,
                    prompt: "\(absPath) is no longer in the template but you've modified it. Delete?"
                )
            ))
        }
    }

    // MARK: - Resolve

    private func resolveConflicts(plan: inout Plan, prompting: Bool, overwriteAll: Bool) throws {
        for index in plan.items.indices {
            guard let pending = plan.items[index].pendingConflict else { continue }

            let chooseOverwrite: Bool
            if prompting {
                chooseOverwrite = Input.readBool(prompt: pending.prompt)
            } else {
                chooseOverwrite = overwriteAll
            }

            if chooseOverwrite {
                plan.items[index].op = pending.overwriteOp
                plan.items[index].resultState = pending.overwriteState
                plan.items[index].manifestHash = pending.overwriteHash
                plan.items[index].pruneParentsAfterDelete = pending.overwritePruneParents
            }
            // If keep: leave op = .noop, state = .keptOrphan, no manifest entry.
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

public struct GeneratedFile: Equatable, CustomStringConvertible {
    public let path: Path
    public let contents: Contents

    public enum Contents: Equatable {
        case file(String)
        case directory
        case copy(Path)
    }

    public var description: String {
        return path.string
    }
}
