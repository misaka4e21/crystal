# Crystal Go Backend

This document records the current implementation status of the experimental Crystal -> Go backend that was added in this branch.

## Summary

The compiler now has an internal backend split:

- the existing LLVM path remains the default
- a new `Crystal::GoBackend` can emit a Go module instead of LLVM IR

The first implemented shape is direct Go source generation, not a separate IR.

## Implemented Pieces

### Compiler integration

- Added `Crystal::BackendKind` with `LLVM` and `Go`
- Added abstract backend base `Crystal::Backend`
- Added `Crystal::Compiler#backend`
- Updated compiler codegen to dispatch to the Go backend instead of LLVM when `backend == Go`
- Wired backend requires into the compiler source tree

Relevant files:

- [src/compiler/crystal/backend.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend.cr)
- [src/compiler/crystal/backend/base.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend/base.cr)
- [src/compiler/crystal/compiler.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/compiler.cr)
- [src/compiler/requires.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/requires.cr)

### Go code generator

The Go backend has been refactored into a modular package under `src/compiler/crystal/backend/go/`:

| File | Status | Responsibility |
|------|--------|---------------|
| [go.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend/go.cr) | ✅ Complete | Entry point and orchestration — `GoBackend` class, `generate()`, `prepare_output_dir()`, `generate_main()`, and delegation to helper modules |
| [go/type_mapper.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend/go/type_mapper.cr) | ✅ Complete | Crystal → Go type mapping — `go_type_for`, `go_type_for_type_ref`, `channel_element_type`, `zero_value_for`, `def_return_type` |
| [go/runtime.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend/go/runtime.cr) | ✅ Complete | Go runtime source code — `Runtime.source` returns the full `runtime/runtime.go` content |
| [go/emitter.cr](/media/btr/data/xyh/code/crystal/crystal/src/compiler/crystal/backend/go/emitter.cr) | ✅ Complete | AST → Go statement/expression emission — `emit_program`, `emit_node`, `emit_call`, `emit_if`, `emit_while`, `emit_assign`, `emit_def`, `emit_class_def`, `emit_expr`, `emit_call_expr` |

The main backend class now acts as a thin coordinator. Type mapping, runtime generation, and AST emission live in dedicated helper classes, which removes the previous duplicated logic and makes the backend easier to extend.

It currently emits:

- `go.mod`
- `main.go`
- `runtime/runtime.go`

The generated module name is currently hard-coded as `crystal_generated`.

Recent refactoring fixes in this branch:

- removed duplicated `TypeMapper` and `Runtime` implementations that were still embedded in `go.cr`
- completed the `Emitter` extraction and moved statement/expression generation into `go/emitter.cr`
- fixed `Type.new(...)` and `allocate` expression emission after the extraction so object construction still generates valid Go
- fixed helper file loading and initialization issues introduced by the modular split

### Runtime support

The generated Go runtime currently includes minimal helpers for:

- `nil` placeholder handling
- `puts` support via formatting helpers
- generic `Channel[T]`
- `Mutex`
- `ConditionVariable`
- simple synchronization wrappers

## Currently Supported Crystal Surface

The backend is still intentionally narrow, but it now covers a useful first slice.

### Expressions and statements

- string, numeric, bool, and nil literals
- local variables
- simple assignment
- `return`
- `if`
- `while`
- top-level expression emission into `main`
- infix operators in both function-style and receiver-style forms:
  - `+`
  - `-`
  - `*`
  - `/`
  - `%`
  - `==`
  - `!=`
  - `<`
  - `<=`
  - `>`
  - `>=`
  - `&&`
  - `||`

### Functions and methods

- top-level `def`
- instance methods
- `initialize`
- implicit return from the last expression
- basic argument type mapping from explicit Crystal restrictions
- return type mapping from semantic info, explicit return type, or a conservative fallback

### Types and objects

- `class`
- `struct`
- typed instance variable declarations
- instance variable reads and writes
- `Type.new`
- `Type.new(args...)` via allocation plus generated `initialize(...)`

### Concurrency primitives

- `spawn`
- `Channel(T).new`
- `channel.send`
- `channel.receive`
- `channel.close`
- `Mutex.new`
- `lock.lock`
- `lock.unlock`
- `lock.synchronize { ... }`
- `ConditionVariable.new(lock)`
- `cv.wait`
- `cv.signal`
- `cv.broadcast`

## Current Type Mapping

The backend prefers explicit AST type references and semantic types when available.

Current mappings include:

- `Bool` -> `bool`
- `Int*` / `UInt*` -> `int`
- `Float*` -> `float64`
- `Char` -> `rune`
- `String` -> `string`
- `Nil` -> `struct{}`
- `Channel(T)` -> `runtime.Channel[T]`

Fallback behavior:

- unknown types may fall back to sanitized Go identifiers
- missing semantic information may fall back to `any`

## Output Shape

The generated program is currently a single-package Go module with a nested runtime package:

```text
out/
  go.mod
  main.go
  runtime/
    runtime.go
```

This is intentionally simple so generated code remains easy to inspect and debug.

## Tests Added

Dedicated backend specs were added in:

- [spec/compiler/go_backend_spec.cr](/media/btr/data/xyh/code/crystal/crystal/spec/compiler/go_backend_spec.cr)

They currently cover:

- `puts`
- top-level typed function
- typed `struct`
- `initialize` and instance method access
- typed channels
- mutex synchronization
- end-to-end: generated Go compiles and produces correct output

Verification performed in this branch:

- `CRYSTAL_HAS_WRAPPER=1 CRYSTAL_CACHE_DIR=/tmp/crystal-cache bin/crystal spec spec/compiler/go_backend_spec.cr`
- Result: `7 examples, 0 failures, 0 errors, 0 pending`

Note:

- the Go build checks in the spec set `GOCACHE=/tmp/go-build-cache`
- the Go build checks use `-buildvcs=false`
- this is necessary in the current sandboxed environment

## CLI Integration

The CLI wiring is now complete. The following commands work end-to-end with `--backend go`:

### `crystal build --backend go`

```bash
# Default: output Go sources to ./<source_stem>/, then build binary there
bin/crystal build --backend go hello.cr

# Specify output directory
bin/crystal build --backend go hello.cr -o myapp

# Specify output binary path (sources go to myapp_src/, binary to myapp)
bin/crystal build --backend go hello.cr -o myapp
```

Output shape:

```text
myapp/              # Go source directory
  go.mod
  main.go
  runtime/
    runtime.go
myapp               # compiled Go binary (after go build)
```

When `-o` has no extension (e.g. `-o myapp`), sources and binary share the same directory.
When `-o` has an extension (e.g. `-o myapp.bin`), sources go to `myapp.bin_src/` and the binary is at `myapp.bin`.

### `crystal run --backend go`

```bash
bin/crystal run --backend go hello.cr
bin/crystal run --backend go -e 'puts "hello"'
```

The `run` command generates Go sources, builds a temporary binary, executes it, then cleans up the temp binary.

### `crystal eval --backend go`

```bash
bin/crystal eval --backend go 'puts 1 + 2'
```

### LLVM-only option rejection

When `--backend go` is active, the following options are rejected with a clear error:

- `--cross-compile`
- `--emit`
- `--ll`
- `--frame-pointers`
- `--target`
- `--mcpu` / `--mattr` / `--mcmodel`
- `--x86-asm-syntax`

Error message: `Go backend does not support the following options: <opts>. Use --backend llvm for these options.`

### Implementation details

Changes in `src/compiler/crystal/command.cr`:

1. `--backend` option moved outside `unless run` block — available in `build`, `run`, and `eval`
2. `build` method: detects Go backend, runs `go build -buildvcs=false` after source generation
3. `run_command` method: detects Go backend, builds to temp executable, runs, cleans up
4. Output path handling: Go backend uses empty `output_extension`, allows directory output
5. LLVM-only option tracking: `llvm_only_options_used` array collects usage, validated before compile

## Important Limitation

The internal compiler backend dispatch and CLI wiring are both implemented.
`crystal build --backend go` and `crystal run --backend go` are stable end-to-end entrypoints.

The backend is validated through both compiler/spec integration tests and CLI-driven end-to-end tests.

## Modularization Progress

The Go backend is being refactored from a single ~700-line file into modular components:

### Completed

- **`TypeMapper`** (`go/type_mapper.cr`) — Extracted all type mapping logic:
  - `go_type_for`, `go_type_for_type_ref`, `go_type_for_arg`
  - `channel_element_type`
  - `zero_value_for`, `def_return_type`
  - Helper methods: `go_const_name`

- **`Runtime`** (`go/runtime.cr`) — Extracted Go runtime source code:
  - `Runtime.source` class method returns the complete `runtime/runtime.go` content
  - Includes: `Channel[T]`, `Mutex`, `ConditionVariable`, synchronization helpers

### Planned

- **`Emitter`** (`go/emitter.cr`) — Extract all AST emission logic:
  - Statement emission: `emit_node`, `emit_call`, `emit_if`, `emit_while`, `emit_assign`, `emit_def`, `emit_class_def`
  - Expression emission: `emit_expr`, `emit_call_expr`
  - Function emission: `emit_function_body`, `emit_method_def`, `emit_top_level_def`
  - Concurrency primitives: `emit_channel_call`, `emit_mutex_call`, `emit_condition_variable_call`
  - Helpers: `go_ident`, `infix_call?`, `channel_type_reference?`, `mutex_type_reference?`, etc.

### Benefits

- **Testability** — Each module can be tested independently
- **Maintainability** — Clear separation of concerns (orchestration, type mapping, AST emission, runtime)
- **Extensibility** — New Crystal features can be added by extending specific modules
- **Readability** — Smaller files with focused responsibilities

## Known Gaps

This is not yet a full Crystal runtime or full Crystal-to-Go lowering.

Major missing or partial areas:

- full Crystal object model fidelity
- inheritance-heavy dispatch semantics
- union and nilable runtime representation
- exceptions and stack unwinding
- blocks/closures beyond the simple cases already emitted
- arrays, hashes, and generic collections beyond the minimal runtime used so far
- modules, macros, metaprogramming-heavy programs
- FFI, pointers, and low-level memory features
- complete stdlib compatibility
- multi-file/package layout beyond the current simple output form

## Recommended Next Steps

1. ~~Finish CLI integration so `build`, `run`, and related flows can reliably select `--backend go`.~~ ✅ Done
2. Replace remaining `any` fallbacks with stronger semantic type lowering.
3. Add arrays, hashes, and a clearer runtime representation for nilable and union types.
4. ~~Expand end-to-end coverage from "generated Go compiles" to "generated Go runs and matches expected output".~~ ✅ Done (1 new e2e test added)
5. Document unsupported Crystal features as explicit compile-time diagnostics.
6. Support `--release` mapping to `go build -ldflags="-s -w"` for smaller binaries.
7. Expand multi-file/package layout support beyond the current single-package output.
