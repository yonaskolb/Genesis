# Genesis

Swift CLI + library for scaffolding projects from YAML/JSON templates. Templates declare `options` (typed inputs) and `files` (Stencil-rendered outputs). Installed via Mint (`mint install yonaskolb/genesis`) or `make install`.

## Layout

- [Sources/Genesis](Sources/Genesis/main.swift) — thin executable entry point.
- [Sources/GenesisCLI](Sources/GenesisCLI) — SwiftCLI-based command layer. [GenerateCommand.swift](Sources/GenesisCLI/GenerateCommand.swift) merges context in this order: env vars matching declared options → `--option-path` file → `--options` argument → interactive prompts → option `value` defaults. Env is filtered to declared option names only, to avoid leaking the shell environment into the manifest.
- [Sources/GenesisKit](Sources/GenesisKit) — the library. Public surface:
  - [GenesisTemplate.swift](Sources/GenesisKit/GenesisTemplate.swift) — decodes the manifest. Optional top-level `name:` and `track:` fields; `name` defaults to the template file's parent directory name, or `"main"` if no parent exists. `TemplateSection` = `options` + `files`.
  - [Option.swift](Sources/GenesisKit/Option.swift) — `OptionType`: `string | boolean | choice | array`. Arrays with child `options` become arrays of contexts; plain arrays split a comma-string.
  - [File.swift](Sources/GenesisKit/File.swift) — `FileType`: `template | contents | copy | directory`. `template`/`copy` default `path` to the source path.
  - [TemplateGenerator.swift](Sources/GenesisKit/TemplateGenerator.swift) — renders via `stencilSwiftEnvironment()` (StencilSwiftKit filters like `camelToSnakeCase`). Handles `file.context` (per-element rendering if array), `file.include` (Stencil `if` expression without braces), and dynamic Stencil-tag paths.
  - [Manifest.swift](Sources/GenesisKit/Manifest.swift) — `.genesis/manifests/{name}.json` schema (`genesis_version`, `options`, `files: [{path, hash, origin}]`) that enables orphan pruning on regen. Pretty-printed, sorted-keys, files alphabetical for clean git diffs. Checked in. SHA-256 via CommonCrypto; `AnyCodable` + `Hasher` are internal.
  - [WriteResult.swift](Sources/GenesisKit/WriteResult.swift) — `writeFiles` return type. `FileResult { path, state }` with `State { created, modified, unchanged, removed, renamed, merged, conflicted, skipped, keptOrphan }`. Also carries `conflictReport`/`conflictReportPath` when conflicts were left for resolving. `WriteResult.description` gives `"3 created, 1 modified"`; `changedDescription()` groups paths under section headers.
- [Templates/XcodeProject](Templates/XcodeProject) — bundled example template.
- [Tests/Fixtures](Tests/Fixtures) — golden-file fixtures; generated output lives under `Tests/Fixtures/generated`. The `.genesis/` subtree there is gitignored as test-produced artifact.

## Key behavior notes

- `GenerationResult.writeFiles` runs in three internal phases — **plan** (read-only walk that classifies every path into a `PlanItem`, runs 3-way merges, and records `Conflict`s), **resolve** (apply `onConflict` policy), **apply** (execute writes/deletes, write the manifest, sync the base mirror, rebuild the conflict report and its copies, then remove empty `.genesis/` dirs). The split is what makes `.error` mode atomic: a throw leaves the destination untouched.
- **Tracking** (`track:` top-level template field, default false; CLI `--track`/`--no-track` override; `writeFiles(track:)` nil → template setting). Tracked = project scaffolds: manifest + base mirror are written, regenerations merge and prune. Untracked = components generated many times into one project: the previous manifest is ignored and never written, nothing is pruned, existing differing files are `collision`s. Only a conflict report (plus its copies) is written, and `GenesisDirectory.cleanUp` removes `.genesis/` once it's resolved. Without this, two component runs shared one manifest and the second pruned the first's files.
- **Base mirror** ([BaseStore.swift](Sources/GenesisKit/BaseStore.swift)): `.genesis/base/{template}/<path>` holds the last template output *applied* to each tracked text file (≤1 MB, UTF-8, no NUL) — plain template output, never the merged result; kept/skipped files stay at the older output. Checked in, so PR diffs show how the template output changed. A mirror file is only used as a base when its SHA-256 matches the manifest entry (stale/hand-edited → whole-file fallback). `sync` rewrites changed entries and deletes untracked ones after each tracked write. Chosen over a content-addressed `objects/` store because hash-named files were unreadable when checked in.
- `.genesis/.gitignore` (written if missing) ignores `conflicts/`, which is temporary.
- **Per-file decision** (`Planner.planContent`, shared by `.file` and `.copy`), comparing disk vs base (previous manifest hash) vs new output: missing → created; disk == new → unchanged; disk == base → template-only change, overwrite (`.modified`); new == base → user-only change, keep it silently (`.unchanged`, base carried forward); all differ → `git merge-file --diff3` ([TextMerge.swift](Sources/GenesisKit/TextMerge.swift)). Clean merge → `.merged` (applied in every mode except `.overwrite`). Overlap → a conflict whose `markers` outcome writes diff3 markers (`yours` / `base` / `template` labels). No matching base in the mirror (collision, or a missing or stale mirror file) or no git → whole-file two-way markers. Binary → no markers possible. After merging or conflicting, the manifest records the **new template output's** hash so it's the base next time.
- `onConflict: ConflictResolution` ([ConflictResolution.swift](Sources/GenesisKit/ConflictResolution.swift)), applied only to real conflicts:
  - `.merge` (default) — write markers, state `.conflicted`; binary files and edited orphans are kept as-is. All are recorded in the conflict report.
  - `.prompt` — `Input.readOption` per conflict (merge/overwrite|delete/keep); falls back to `.error` without a TTY.
  - `.overwrite` — template wins (no merging at all; deletes diverged orphans).
  - `.keep` — user wins (`.skipped`, or `.keptOrphan` for orphans). Kept files keep their previous manifest hash so the base survives.
  - `.error` — throw `ConflictsError`; no writes happen.
- **Renames** (`Planner.planRenames`, before the orphan pass, skipped under `.overwrite`): each manifest entry records an `origin` (`GeneratedFile.origin` = unrendered `path` + ` <- ` + source, plus `/child` for files inside copied dirs), which stays the same when an option changes the rendered path. If exactly one old path that's no longer generated and exactly one newly created path share an origin, it's a rename: unedited → write new, delete old (`.renamed`, `FileResult.previousPath`); edited text → 3-way merge (ours = old file, base = old mirror, theirs = new output) written to the new path, old deleted; overlap → conflict whose `keep` leaves the old file (`.keptOrphan`) and creates the new one, while `markers`/`overwrite` delete the old. Report entries get `previous_path`. Ambiguous or binary → normal created + orphan handling. Older manifests without `origin` never match.
- A `Conflict` has one of three reasons: `.userEdit`, `.collision` (dest exists with no previous manifest entry), `.divergedOrphan` (orphan the user modified).
- **Conflict report** ([ConflictReport.swift](Sources/GenesisKit/ConflictReport.swift)): `.genesis/conflicts/{template}.json` with template name/path, options, and per entry `path`, `reason`, `status` (`conflict_markers` | `kept_local`), `source` (template file relative to the template dir), and `base`/`ours`/`theirs` paths to readable copies at `.genesis/conflicts/{template}/{base|ours|theirs}/<path>` (the mirror itself has already moved on to the new output). Rewritten every generation, deleted when there are none. `ConflictReport.refresh` drops entries resolved on disk. `agentPrompt(reportPath:)` builds resolver instructions.
- User-added files inside a managed copy dir (no manifest entry, not in source) are preserved silently and invisible to `WriteResult`. The plan's `handledPaths` lets the orphan pass skip paths the copy walk already accounted for.
- CLI ([GenerateCommand.swift](Sources/GenesisCLI/GenerateCommand.swift)): `--on-conflict <merge|prompt|overwrite|keep|error>` (default `merge`). `--resolver <command>` runs via bash in the destination when a report exists, with `agentPrompt` on stdin and `$GENESIS_CONFLICT_REPORT` set (e.g. `--resolver "claude -p"`); then the report is refreshed. If conflict markers remain the command exits 1 before `post_gen`/`verify`.
- An option with a `value` is not prompted (the rendered value is used) unless `generate(askAll: true)` / CLI `--ask-all`, which prompts with `question [default]` and accepts empty input as the default. Array options with child `options` always take their `value` without asking. `Answer.question` stays the bare question.
- `option.include` uses the same expression form as `file.include` (shared `TemplateGenerator.evaluate`), checked against earlier answers before anything else. False → the option is removed from the context: not prompted, not required, and any passed value is dropped.
- **`genesis diff`** ([DiffCommand.swift](Sources/GenesisCLI/DiffCommand.swift)): same option/flag inputs as `generate` (shared via [OptionLoader.swift](Sources/GenesisCLI/OptionLoader.swift)), calls the public read-only `GenerationResult.plan(path:onConflict:track:)` → `[PlannedChange]` ([PlannedChange.swift](Sources/GenesisKit/PlannedChange.swift): state, previousPath, current, previousCurrent, proposed, base, templateOutput). `plan` and `writeFiles` share `makePlan`; plan resolves `.prompt`/`.error` as `.merge`. Prints a per-file summary plus `git diff --no-index` diffs (disk → proposed, or base → template output with `--template-only`); `--stat` skips diffs. Exits 1 (`CLI.Error(exitStatus:)`, no `exit()` so it's testable) when anything would change.
- `replaceString` only renders if the string contains `{` — cheap skip for plain strings.
- `option.set` (defaults to `name`) and `option.branch` exist in the model but branching is commented out in the generator — treat as unimplemented.
- `--options` parses as comma-separated `key: value` pairs ([CommandLineOptionsParser.swift](Sources/GenesisCLI/CommandLineOptionsParser.swift)); escape literal commas as `\,`, and `[a, b]` gives an array.
- Paths in `template:`/`copy:` are resolved relative to the manifest's parent directory via `FileSystemLoader`.

## Build / test

- `swift build` / `swift test` — standard SwiftPM.
- `make install` — arm64+x86_64 release, copies to `/usr/local/bin/genesis`.
- `make format_code` — SwiftFormat with repo conventions (`--wraparguments beforefirst`, header strip).
- `make release` — bumps version in [GenesisCLI.swift](Sources/GenesisCLI/GenesisCLI.swift), commits, tags.

## Related: GenesisTemplates (`../GenesisTemplates`)

Separate working directory holding real templates consumed by this tool: `SwiftComponent`, `ComponentApp`, `SwiftApp`. Each has `template.yml` + `example.yml` (for non-interactive runs). [generate.sh](../GenesisTemplates/generate.sh) loops every subdir and runs `mint run genesis generate <t>/template.yml --destination generated/<t> -p <t>/example.yml`. `SwiftApp` is the most complete example — demonstrates feature flags (`include_demo`, `include_snapshot`, etc.), `value` defaults with Stencil, and `include:` conditionals.

## Conventions

- Commit style (from `git log`): short lowercase imperative, no prefix (e.g. "allow array option to be a string with commas").
- Swift 5.0 tools version, 5-dependency tree (StencilSwiftKit, Yams, PathKit, Rainbow, SwiftCLI). Don't add deps casually.
