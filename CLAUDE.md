# Genesis

Swift CLI + library for scaffolding projects from YAML/JSON templates. Templates declare `options` (typed inputs) and `files` (Stencil-rendered outputs). Installed via Mint (`mint install yonaskolb/genesis`) or `make install`.

## Layout

- [Sources/Genesis](Sources/Genesis/main.swift) — thin executable entry point.
- [Sources/GenesisCLI](Sources/GenesisCLI) — SwiftCLI-based command layer. [GenerateCommand.swift](Sources/GenesisCLI/GenerateCommand.swift) merges context in this order: env vars matching declared options → `--option-path` file → `--options` argument → interactive prompts → option `value` defaults. Env is filtered to declared option names only, to avoid leaking the shell environment into the manifest.
- [Sources/GenesisKit](Sources/GenesisKit) — the library. Public surface:
  - [GenesisTemplate.swift](Sources/GenesisKit/GenesisTemplate.swift) — decodes the manifest. Optional top-level `name:` field; defaults to the template file's parent directory name, or `"main"` if no parent exists. `TemplateSection` = `options` + `files`.
  - [Option.swift](Sources/GenesisKit/Option.swift) — `OptionType`: `string | boolean | choice | array`. Arrays with child `options` become arrays of contexts; plain arrays split a comma-string.
  - [File.swift](Sources/GenesisKit/File.swift) — `FileType`: `template | contents | copy | directory`. `template`/`copy` default `path` to the source path.
  - [TemplateGenerator.swift](Sources/GenesisKit/TemplateGenerator.swift) — renders via `stencilSwiftEnvironment()` (StencilSwiftKit filters like `camelToSnakeCase`). Handles `file.context` (per-element rendering if array), `file.include` (Stencil `if` expression without braces), and dynamic Stencil-tag paths.
  - [Manifest.swift](Sources/GenesisKit/Manifest.swift) — `.genesis/manifests/{name}.json` schema (`genesis_version`, `options`, `files: [{path, hash}]`) that enables orphan pruning on regen. Pretty-printed, sorted-keys, files alphabetical for clean git diffs. Checked in. SHA-256 via CommonCrypto; `AnyCodable` + `Hasher` are internal.
  - [WriteResult.swift](Sources/GenesisKit/WriteResult.swift) — `writeFiles` return type. `FileResult { path, state }` with `State { created, modified, unchanged, removed, keptOrphan }`. `WriteResult.description` gives `"3 created, 1 modified"`; `changedDescription()` groups paths under section headers.
- [Templates/XcodeProject](Templates/XcodeProject) — bundled example template.
- [Tests/Fixtures](Tests/Fixtures) — golden-file fixtures; generated output lives under `Tests/Fixtures/generated`. The `.genesis/` subtree there is gitignored as test-produced artifact.

## Key behavior notes

- `GenerationResult.writeFiles` returns a `WriteResult` and handles three content cases: string write, directory mkpath, or filesystem copy (deletes destination first). Writes `.genesis/manifests/{templateName}.json` alongside.
- Orphan pruning: on regen, files in the previous manifest but not the new output are checked by hash. Identical → delete and report as `.removed` (plus empty-parent cleanup, which refuses to descend into `.genesis/`); diverged + interactive → prompt via `Input.readBool`; diverged + non-interactive → `.keptOrphan` (manual cleanup).
- `copy:` of a directory is wholesale-replacement (delete + copy). Fine-grained per-file protection is scoped in [TemplateGenerator.swift](Sources/GenesisKit/TemplateGenerator.swift) as a TODO — the manifest already tracks per-file hashes inside copied dirs, so the data's there.
- `replaceString` only renders if the string contains `{` — cheap skip for plain strings.
- `option.set` (defaults to `name`) and `option.branch` exist in the model but branching is commented out in the generator — treat as unimplemented.
- `--options` parses as comma-separated `key: value` pairs; commas inside values aren't escapable.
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
