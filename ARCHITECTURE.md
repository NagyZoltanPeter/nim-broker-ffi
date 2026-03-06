# Nim Broker Library — Implementation Plan

## Project Overview

A Nim 2.0+ library implementing **ApiEventBroker** / **ApiRequestBroker** patterns with C++ FFI bindings. Named with `api_` prefix to distinguish from the existing `EventBroker`/`RequestBroker` in logos-delivery. Built as a static library, linked with generated C++ stubs via CMake. Cross-boundary data uses CBOR serialization over `allocShared` buffers.

**Target platforms**: Linux, macOS, Windows (Android/iOS deferred).
**Error model**: `Result[T, string]` on Nim side (nim-results), `tl::expected<T, std::string>` on C++ side.

---

## 1. Repository Structure

```
nim-broker/
├── CMakeLists.txt                  # Top-level: orchestrates nimble + C++ build
├── nim-broker.nimble               # Nimble package definition
├── nim.cfg                         # Compiler flags: --mm:arc, --app:staticlib, --noMain
├── config.nims                     # Nimscript build helpers
│
├── src/
│   ├── nim_broker.nim              # Library entry: NimMain, init/teardown exports
│   ├── broker/
│   │   ├── api_event_broker.nim    # ApiEventBroker: pub/sub, listener registry
│   │   ├── api_request_broker.nim  # ApiRequestBroker: req/reply, handler registry (max 3 signatures)
│   │   ├── dispatcher.nim          # Per-module channel-pair dispatch loop
│   │   └── types.nim               # Shared types: BrokerMessage, Envelope, Result[T, string]
│   ├── module/
│   │   ├── module_context.nim      # ModuleContext: per-module broker set, lifecycle
│   │   └── registry.nim            # Module instance registry (hard cap: 8)
│   ├── ffi/
│   │   ├── exports.nim             # {.exportc, cdecl, dynlib.} flat C ABI surface
│   │   ├── buffer.nim              # allocShared/deallocShared buffer helpers
│   │   └── codegen.nim             # Nim macro C++ stub generator (Tier 1)
│   └── serialization/
│       ├── cbor.nim                # CBOR encode/decode (wraps nimble cbor or libcbor)
│       └── envelope.nim            # Envelope: tag + payload + metadata + reply channel ref
│
├── cpp/                            # C++ binding layer
│   ├── CMakeLists.txt              # Builds C++ static lib, links Nim static lib
│   ├── include/
│   │   └── nim_broker/
│   │       ├── broker.hpp          # Main C++ API header (hand-written template)
│   │       ├── api_event_broker.hpp    # ApiEventBroker C++ wrapper
│   │       ├── api_request_broker.hpp  # ApiRequestBroker C++ wrapper
│   │       ├── module_context.hpp  # ModuleContext C++ wrapper
│   │       ├── types.hpp           # C++ mirror types: tl::expected<T, std::string>, buffer RAII
│   │       └── ffi.h              # Raw C ABI declarations (generated or hand-maintained)
│   ├── src/
│   │   ├── broker.cpp              # C++ wrapper implementation
│   │   ├── api_event_broker.cpp    # ApiEventBroker C++ impl
│   │   ├── api_request_broker.cpp  # ApiRequestBroker C++ impl
│   │   └── module_context.cpp      # ModuleContext C++ impl
│   ├── third_party/
│   │   └── tl/
│   │       └── expected.hpp        # TartanLlama/expected header-only (vendored)
│   └── generated/                  # AUTO-GENERATED stubs (from codegen step)
│       ├── ffi_bindings.h          # C function declarations
│       └── ffi_bindings.cpp        # Thunk implementations
│
├── codegen/                        # Standalone codegen tool (Tier 2 fallback)
│   ├── codegen.nim                 # nimble task: reads API defs → writes C++ stubs
│   └── templates/                  # String templates for C++ output
│       ├── class_wrapper.cpp.tmpl
│       ├── header.hpp.tmpl
│       └── ffi_decl.h.tmpl
│
├── tests/
│   ├── nim/                        # Nim unit tests (testament)
│   │   ├── test_api_event_broker.nim
│   │   ├── test_api_request_broker.nim
│   │   └── test_serialization.nim
│   └── cpp/                        # C++ integration tests
│       ├── CMakeLists.txt
│       ├── test_api_event_broker.cpp
│       └── test_api_request_broker.cpp
│
└── cmake/
    ├── FindNim.cmake               # Locate nim/nimble, set paths
    ├── NimBuild.cmake              # Custom function: nim_static_library()
    └── Platform.cmake              # Platform detection: Linux/macOS/Windows toolchain logic
```

---

## 2. Functional Parts (Build Order)

### Part A — Nim Core Types & Serialization

**Scope**: `src/broker/types.nim`, `src/serialization/*`

- `BrokerMessage`: opaque envelope carrying tag (string), payload (seq[byte]), metadata
- `Envelope`: wraps CBOR-encoded payload + routing info (source module, target handler) + **reply channel reference** (one-shot `AsyncChannel` pointer for request/reply flows)
- CBOR encode/decode — wrap a nimble CBOR package (e.g. `nim-cbor` or `cbor`)
- Compile-flag switchable: `when defined(useJson)` for debug, `when defined(useProtobuf)` for future
- All heap allocations via `allocShared` / `deallocShared` — no GC heap for anything crossing FFI
- **Error model**: all fallible operations return `Result[T, string]` using [nim-results](https://github.com/arnetheduck/nim-results). Error payloads are human-readable strings describing what went wrong. No error codes — the string *is* the error.

**Deliverable**: Pure Nim module, no FFI dependency. Testable standalone.

---

### Part B — ApiEventBroker

**Scope**: `src/broker/api_event_broker.nim`

Named `ApiEventBroker` to distinguish from the existing `EventBroker` in logos-delivery (`waku/common/broker`). This is the FFI-facing event layer for cross-language pub/sub.

- Pub/sub with typed events identified by string tag
- Listener registry: `Table[string, seq[ListenerCallback]]`
- `ListenerCallback = proc(payload: ptr UncheckedArray[byte], len: int) {.cdecl.}`
- `emit(tag, payload)` → iterates listeners synchronously in emitter's thread
- `subscribe(tag, cb) → Result[ListenerHandle, string]`
- `unsubscribe(handle) → Result[void, string]`
- Thread-safety: listeners run in Nim thread; C++ callbacks must be thread-safe on C++ side

**Deliverable**: Nim module + testament tests.

---

### Part C — ApiRequestBroker

**Scope**: `src/broker/api_request_broker.nim`

Named `ApiRequestBroker` to distinguish from the existing `RequestBroker` in logos-delivery. This is the FFI-facing request/reply layer.

- Request/reply with blocking semantics from caller POV
- Handler registry: `Table[string, HandlerCallback]`
- `HandlerCallback = proc(req: ptr UncheckedArray[byte], reqLen: int, resp: ptr ptr UncheckedArray[byte], respLen: ptr int): cint {.cdecl.}`
- `request(tag, payload) → Future[Result[seq[byte], string]]` (chronos future)
- `registerHandler(tag, cb) → Result[void, string]`
- `unregisterHandler(tag) → Result[void, string]`
- **Hard limit: max 3 handler signatures per ApiRequestBroker instance** — enforced at compile time via Nim macro. Attempting to register a 4th signature is a compile-time error (if statically known) or returns `Result.err("max 3 handler signatures exceeded")` at runtime.
- **Reply channel design (Option B — per-request reply channel)**:
  - Caller creates a one-shot `AsyncChannel[Envelope]` before sending the request
  - The request `Envelope` carries a pointer/reference to this reply channel
  - Handler receives the request, processes it, sends the response back on the reply channel
  - Caller `await`s a single read from the reply channel, then destroys it
  - This fully decouples caller and handler — handler doesn't need to know the caller's identity
  - The one-shot channel is allocated via `allocShared`, owned by the caller, freed after reply or timeout

**Deliverable**: Nim module + testament tests.

---

### Part D — Dispatcher & AsyncChannel Integration

**Scope**: `src/broker/dispatcher.nim`

- Wraps `nim-async-channels` (MPMC, chronos-aware)
- **Per-module channel pair topology (Option B)**:
  - Each `ModuleContext` owns a dedicated channel pair: `inbound: AsyncChannel[Envelope]` + `outbound: AsyncChannel[Envelope]`
  - Inbound: messages arriving *to* the module (events + requests targeted at this module's handlers)
  - Outbound: messages originating *from* the module (emitted events + outgoing requests)
  - A central router reads all outbound channels and fans out to the correct inbound channel(s) based on envelope tag routing
  - Isolation: a slow module's full inbound channel doesn't block other modules
- Dispatch loop per module: reads from inbound channel, routes to ApiEventBroker or ApiRequestBroker by envelope type
- For request/reply: the envelope carries the one-shot reply channel ref — dispatcher delivers the request to the handler's module inbound channel; handler writes response to the reply channel directly
- Backpressure: bounded channels with configurable per-module capacity

**Deliverable**: Nim module integrating Parts B + C.

---

### Part E — ModuleContext & Registry

**Scope**: `src/module/*`

- `ModuleContext`: owns one ApiEventBroker + one ApiRequestBroker instance + dedicated channel pair (inbound/outbound)
- Lifecycle: `create → init → start → stop → destroy`
- Registry: `array[8, Option[ModuleContext]]` — fixed-size, global, thread-safe access via lock
- **Hard cap: 8 module instances per process**. `module_create` returns `Result.err("module limit (8) reached")` when full. This is a compile-time constant (`const MaxModules = 8`) so the registry is a fixed array, no heap allocation.
- Module lookup by name: `Table[string, int]` mapping name → slot index (max 8 entries)

**Deliverable**: Nim module + integration tests.

---

### Part F — FFI Export Layer (Nim → C ABI)

**Scope**: `src/ffi/*`

- Flat C ABI surface: every exported proc is `{.exportc, cdecl.}`
- Naming convention: `nimbroker_<module>_<action>` (e.g. `nimbroker_api_event_subscribe`)
- `nimbroker_init()` → calls `NimMain()`, initializes GC (ARC), sets up global state
- `nimbroker_teardown()` → cleanup
- Buffer protocol:
  - Nim allocates via `allocShared`, returns `(ptr, len)` pair
  - C++ caller frees via `nimbroker_free(ptr)`
  - C++ passes owned buffers; Nim copies into managed memory
- **Error convention**: return `cint` (0=ok, non-zero=error). On error, an error string is written to a caller-provided `(ptr cstring, ptr cint)` out-param pair. The string is `allocShared`-allocated; caller must `nimbroker_free` it. This mirrors the `Result[T, string]` model across FFI.

**Exported functions (minimal surface)**:
```
nimbroker_init() → cint
nimbroker_teardown() → cint
nimbroker_module_create(name: cstring, errMsg: ptr cstring, errLen: ptr cint) → pointer
nimbroker_module_destroy(ctx: pointer) → cint
nimbroker_api_event_subscribe(ctx: pointer, tag: cstring, cb: pointer, handle: ptr uint64, errMsg: ptr cstring) → cint
nimbroker_api_event_unsubscribe(ctx: pointer, handle: uint64) → cint
nimbroker_api_event_emit(ctx: pointer, tag: cstring, data: ptr byte, len: cint) → cint
nimbroker_api_request(ctx: pointer, tag: cstring, req: ptr byte, reqLen: cint, resp: ptr ptr byte, respLen: ptr cint, errMsg: ptr cstring) → cint
nimbroker_api_register_handler(ctx: pointer, tag: cstring, cb: pointer, errMsg: ptr cstring) → cint
nimbroker_free(p: pointer)
```

**Deliverable**: Nim module exporting C ABI. Verifiable via `nm` on the `.a` / `.lib` file.

---

### Part G — C++ Stub Code Generation

**Scope**: `src/ffi/codegen.nim` + `codegen/*` (Tier 2 fallback)

**Strategy: Tier 1 first, fall back to Tier 2 if infeasible.**

**Tier 1 — Nim compile-time macro (attempt first)**:
- Nim macro reads annotated proc signatures from `exports.nim`
- At compile time, generates `.h` and `.cpp` files via `staticExec` or `writeFile` in a `nimscript` task
- Output: `cpp/generated/ffi_bindings.h` + `ffi_bindings.cpp`
- If this works, no separate build step needed — codegen is part of Nim compilation
- Risk: complex C++ template generation inside Nim macros can be fragile. If it becomes unmaintainable → Tier 2.

**Tier 2 — Separate nimble task (fallback)**:
- `nimble codegen` task defined in `.nimble` file
- Reads a Nim DSL or annotated API definition file
- Uses pre-written C++ templates from `codegen/templates/`
- Generates `cpp/generated/*` files
- CMake calls `nimble codegen` as a custom command before C++ compilation

**What gets generated**:
- `ffi_bindings.h`: `extern "C"` declarations matching Nim exports
- `ffi_bindings.cpp`: thin thunks if needed (mostly just includes)

**What is hand-written (template classes in `cpp/include/`)**:
- `ApiEventBroker` C++ class wrapping C ABI calls
- `ApiRequestBroker` C++ class wrapping C ABI calls
- `ModuleContext` C++ class wrapping lifecycle
- `types.hpp`:
  - `tl::expected<T, std::string>` — vendored from [TartanLlama/expected](https://github.com/TartanLlama/expected). This mirrors `Result[T, string]` from Nim side. Single header, no deps, C++11/14/17/20 compatible.
  - `std::span<uint8_t>` for zero-copy buffer views
  - `NimBuffer` RAII wrapper: holds `(ptr, len)` from Nim, calls `nimbroker_free` in destructor, move-only
  - Error propagation pattern: every C ABI call returns `cint` + optional `errMsg`. The C++ wrapper converts this to `tl::expected<T, std::string>` — on error, reads the `errMsg` cstring, wraps in `std::string`, frees the cstring via `nimbroker_free`.
- `std::function` callback adapter: converts `std::function<void(std::span<const uint8_t>)>` to C function pointer + userdata via a trampoline

**C++20 pure STL + tl::expected constraints**:
- No Boost, no external deps beyond vendored `tl/expected.hpp`
- `std::span`, `std::string_view` for zero-copy views
- `std::function` for type-erased callbacks
- `tl::expected<T, std::string>` as the universal error type (not `std::expected` — that's C++23)

**Deliverable**: Working codegen pipeline producing compilable C++ stubs.

---

### Part H — CMake Build System

**Scope**: `CMakeLists.txt`, `cmake/*`, `cpp/CMakeLists.txt`

**Build flow**:
```
cmake --build .
  ├── 1. [Tier 1] codegen runs as part of Nim compile  — OR —
  │      [Tier 2] nimble codegen    (generate C++ stubs as separate step)
  ├── 2. nimble build              (compile Nim → libnim_broker.a / .lib)
  ├── 3. g++/clang++/MSVC compile  (compile C++ sources + generated stubs)
  └── 4. ar/lib combine            (link C++ .o + Nim static lib → combined output)
```

**CMake details**:
- `FindNim.cmake`: locates `nim` and `nimble` binaries, extracts version, validates ≥ 2.0
- `Platform.cmake`: platform-specific logic
  - **Linux**: g++12+ or clang++14+, static lib via `ar`, output `libnim_broker.a`
  - **macOS**: AppleClang / clang++, universal binary support (`CMAKE_OSX_ARCHITECTURES`), output `libnim_broker.a`. Nim cross-compiles for arm64/x86_64 via `--cpu:arm64` / `--cpu:amd64`
  - **Windows**: MSVC (cl.exe) or MinGW g++, output `nim_broker.lib`. Nim uses `--cc:vcc` for MSVC or `--cc:gcc` for MinGW. `lib.exe` or `ar` for combining. Export def files if needed for DLL future.
  - **Android/iOS**: deferred, but CMake structure accommodates future toolchain files
- `nim_static_library()` custom function:
  - Calls `nimble build` with `--app:staticLib --mm:arc --noMain`
  - Platform-conditional: passes `--os:windows`/`--os:macosx`/`--os:linux` and appropriate `--cc:` flag
  - Captures output static lib path
  - Creates imported static library target
- `add_custom_command` for Tier 2 codegen step (runs before C++ compile, skipped if Tier 1)
- C++ target: `add_library(nim_broker_cpp STATIC ...)`, links `nim_broker_nim` imported target
  - `target_compile_features(nim_broker_cpp PUBLIC cxx_std_20)`
  - `tl/expected.hpp` included via `target_include_directories` from `cpp/third_party/`
- Final combined target: platform-appropriate archive merge
- Install target: exports headers + combined static lib + CMake config package
- Test targets: C++ integration tests linking the combined lib

**Deliverable**: Full CMake project, `cmake && make` (or `cmake --build .`) produces usable library on Linux/macOS/Windows.

---

### Part I — Testing

**Nim tests** (testament):
- Unit tests for ApiEventBroker, ApiRequestBroker
- Serialization round-trip tests
- Module lifecycle tests (including cap-at-8 enforcement)
- Reply channel creation/teardown/timeout tests
- Per-module channel isolation tests

**C++ tests**:
- Integration tests calling through the C++ wrapper classes (`ApiEventBroker`, `ApiRequestBroker`, `ModuleContext`)
- Verify `tl::expected<T, std::string>` error propagation matches Nim `Result[T, string]`
- Callback delivery verification
- Memory leak detection (valgrind on Linux, leaks on macOS)
- Thread-safety smoke tests
- Cross-platform CI: Linux (gcc + clang), macOS (AppleClang), Windows (MSVC + MinGW)

---

## 3. Dependency Summary

| Dependency | Purpose | Source |
|---|---|---|
| Nim ≥ 2.0 | Language compiler | system |
| nimble | Build + package manager | bundled with Nim |
| chronos | Async runtime | nimble |
| nim-async-channels | MPMC async channels | nimble (status-im) |
| cbor (TBD) | CBOR serialization | nimble or libcbor FFI |
| nim-results | `Result[T, string]` type | nimble (arnetheduck) |
| tl::expected | `tl::expected<T,E>` for C++ | vendored header (TartanLlama/expected) |
| cmake ≥ 3.20 | Build orchestration | system |
| C++20 compiler | g++12+ / clang++14+ / MSVC 19.29+ | system |

---

## 4. Resolved Design Decisions

| # | Decision | Choice | Impact |
|---|---|---|---|
| Q1 | Reply channel design | **Option B — per-request one-shot AsyncChannel** | Envelope carries reply channel ref. Caller creates, awaits, destroys. Fully decoupled. |
| Q2 | Channel topology | **Option B — per-module channel pair** (inbound + outbound) | Central router fans out. Module isolation. No single-bus bottleneck. |
| Q3 | Module instance cap | **Hard cap: 8** | Fixed-size `array[8, ...]` registry. Compile-time const. No heap alloc for registry. |
| Q4 | C++ standard | **C++20 max** | Use `tl::expected<T, std::string>` (vendored TartanLlama/expected header). Not `std::expected` (C++23). |
| Q5 | Error model | **`Result[T, string]` (nim-results)** on Nim side, **`tl::expected<T, std::string>`** on C++ side | Errors are descriptive strings. No error codes. FFI boundary: `cint` return + `allocShared` cstring out-param → C++ wraps into `tl::expected`. |
| Q6 | Max handler signatures | **Hard limit: 3 per ApiRequestBroker** | Nim macro enforces at compile time where statically known. Runtime fallback returns error string. |
| Q7 | Codegen approach | **Tier 1 first** (Nim macro), Tier 2 (nimble task) as fallback | Only maintain one path. If Tier 1 proves infeasible, switch entirely to Tier 2. |
| Q8 | Target platforms | **Linux / macOS / Windows** now. Android / iOS deferred. | CMake `Platform.cmake` handles toolchain differences. Nim cross-compile flags per platform. |

---

## 5. Implementation Order

```
Phase 1 (Foundation):    Part A → Part B → Part C
Phase 2 (Integration):   Part D → Part E
Phase 3 (FFI Surface):   Part F
Phase 4 (C++ Binding):   Part G → Hand-written C++ wrappers
Phase 5 (Build System):  Part H
Phase 6 (Testing):       Part I
```

Each phase is independently testable. Phase 3 produces a `.a` verifiable with `nm`. Phase 4 produces compilable C++. Phase 5 ties it all together.