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

    @discardableResult
    public func writeFiles(
        path: Path,
        genesisVersion: String = "unknown",
        interactive: Bool = false
    ) throws -> WriteResult {
        let previousManifest = try Manifest.read(from: Manifest.path(in: path, templateName: templateName))
        var fileResults: [FileResult] = []
        var entries: [Manifest.FileEntry] = []

        for file in files {
            let filePath = path + file.path
            switch file.contents {
                case .file(let contents):
                    let newHash = Hasher.sha256(contents)
                    let state = try computeFileState(at: filePath, newHash: newHash)
                    try filePath.parent().mkpath()
                    try filePath.write(contents)
                    fileResults.append(FileResult(path: file.path, state: state))
                    entries.append(Manifest.FileEntry(path: file.path.string, hash: newHash))

                case .directory:
                    let state: FileResult.State = filePath.exists ? .unchanged : .created
                    try filePath.mkpath()
                    fileResults.append(FileResult(path: file.path, state: state))

                case .copy(let sourcePath):
                    try writeCopy(
                        source: sourcePath,
                        destination: filePath,
                        manifestPath: file.path,
                        root: path,
                        fileResults: &fileResults,
                        entries: &entries
                    )
            }
        }

        if let previous = previousManifest {
            let newPaths = Set(entries.map { $0.path })
            let orphans = previous.files.filter { !newPaths.contains($0.path) }
            for orphan in orphans {
                let orphanPath = path + Path(orphan.path)
                guard orphanPath.exists else { continue }
                let currentHash = (try? Hasher.sha256(file: orphanPath)) ?? ""
                let shouldDelete: Bool
                if currentHash == orphan.hash {
                    shouldDelete = true
                } else if interactive {
                    shouldDelete = Input.readBool(prompt: "\(orphanPath) has been modified since last generation. Delete?")
                } else {
                    shouldDelete = false
                }

                if shouldDelete {
                    try orphanPath.delete()
                    pruneEmptyParents(of: orphanPath, stopAt: path)
                    fileResults.append(FileResult(path: Path(orphan.path), state: .removed))
                } else {
                    fileResults.append(FileResult(path: Path(orphan.path), state: .keptOrphan))
                }
            }
        }

        // Manifest write happens AFTER the orphan loop on purpose: the loop's
        // pruneEmptyParents can delete the `.genesis/` directory if a pruned
        // orphan leaves it empty, and this write recreates it. If you ever
        // reorder these two blocks, pruneEmptyParents' explicit `.genesis/`
        // skip is what keeps the manifest dir safe — don't remove that either.
        let manifest = Manifest(genesisVersion: genesisVersion, options: context, files: entries)
        try manifest.write(to: Manifest.path(in: path, templateName: templateName))

        return WriteResult(files: fileResults)
    }

    private func computeFileState(at path: Path, newHash: String) throws -> FileResult.State {
        guard path.exists else { return .created }
        let existingHash: String
        do {
            existingHash = try Hasher.sha256(file: path)
        } catch {
            // Couldn't read the existing file to compare — treat as modified
            // so the write still goes through, but surface why so permission
            // or I/O issues don't silently look like churn.
            FileHandle.standardError.write(Data("warning: could not hash \(path) for diff: \(error)\n".utf8))
            return .modified
        }
        return existingHash == newHash ? .unchanged : .modified
    }

    private func writeCopy(
        source: Path,
        destination: Path,
        manifestPath: Path,
        root: Path,
        fileResults: inout [FileResult],
        entries: inout [Manifest.FileEntry]
    ) throws {
        if source.isFile {
            let newHash = try Hasher.sha256(file: source)
            let state = try computeFileState(at: destination, newHash: newHash)
            try destination.parent().mkpath()
            // Copy to a sibling temp path then move onto destination so a
            // failed copy doesn't leave the destination deleted-but-not-replaced.
            let tempPath = try makeTempPath(next: destination)
            try source.copy(tempPath)
            if destination.exists {
                try destination.delete()
            }
            try tempPath.move(destination)
            fileResults.append(FileResult(path: manifestPath, state: state))
            entries.append(Manifest.FileEntry(path: manifestPath.string, hash: newHash))
            return
        }

        // Directory copy is currently wholesale replacement: copy the source
        // tree to a staging path, delete the existing destination, then swap
        // the staging tree in. The FileResult states we produce below are
        // accurate (created / unchanged / modified per child), but user edits
        // to files inside a copied directory are silently clobbered on regen —
        // unlike top-level `.file` outputs which get keptOrphan protection via
        // the manifest hash check.
        //
        // Note: when the fine-grained per-file upgrade below lands, the file
        // branch of writeCopy could switch from delete-then-move to
        // `FileManager.replaceItemAt` to eliminate the sub-millisecond window
        // where the destination doesn't exist. Not worth doing for directories
        // (replaceItemAt isn't reliable for tree replacement), and not worth
        // doing in two places — so it's deferred to land alongside this TODO.
        //
        // TODO: fine-grained copy-dir regeneration with orphan protection.
        // The manifest already tracks per-file hashes for copied-dir contents
        // (we expand each child into its own FileEntry below), so the data we
        // need is in place. Remaining work:
        //   1. Stop wholesale delete+copy. Instead walk the source, per-file:
        //      a. hash source file (= new hash)
        //      b. if dest file exists, hash it (= current disk hash)
        //      c. three-way check against the previous manifest entry:
        //         - current disk == manifest → template owns it, safe to overwrite
        //           (emit .unchanged or .modified based on new vs current)
        //         - current disk != manifest → user edit, prompt in interactive
        //           mode, keep otherwise (emit .keptOrphan and don't copy)
        //         - no manifest entry for this path → user-added file, preserve
        //   2. After source traversal, handle orphans: files in the previous
        //      manifest under this copy target that are no longer in the source.
        //      Same prompt-or-keep logic as top-level orphans.
        //   3. Files on disk that are neither in source nor in manifest = user
        //      additions inside the managed dir — leave alone, don't report.
        //   4. New tests: user-edited file inside copy dir (keptOrphan), user-added
        //      file (preserved + invisible to WriteResult), source-removed file
        //      (orphan flow), source-modified file (.modified).
        // Rough estimate: ~100-150 LOC here + supporting logic, 3-4 new tests.
        // See .genesis/manifests/ entries under copied paths for the existing
        // per-file hash coverage this would build on.
        var existingHashes: [String: String] = [:]
        if destination.exists, destination.isDirectory {
            for child in try destination.recursiveChildren() where child.isFile {
                let rel = try relativePath(of: child, to: destination)
                existingHashes[rel] = (try? Hasher.sha256(file: child)) ?? ""
            }
        }
        try destination.parent().mkpath()
        // Copy source tree to a sibling temp path, then swap onto destination.
        // If the copy fails partway, the destination tree stays intact.
        let tempPath = try makeTempPath(next: destination)
        try source.copy(tempPath)
        if destination.exists {
            try destination.delete()
        }
        try tempPath.move(destination)

        for child in try destination.recursiveChildren() where child.isFile {
            let relativeToRoot = try relativePath(of: child, to: root)
            let relativeToCopyDest = try relativePath(of: child, to: destination)
            let newHash = try Hasher.sha256(file: child)
            let state: FileResult.State
            if let oldHash = existingHashes[relativeToCopyDest] {
                state = oldHash == newHash ? .unchanged : .modified
            } else {
                state = .created
            }
            fileResults.append(FileResult(path: Path(relativeToRoot), state: state))
            entries.append(Manifest.FileEntry(path: relativeToRoot, hash: newHash))
        }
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
