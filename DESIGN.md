# nim-broker-ffi — Design Reference

## Overview

A Nim library that elevates the EventBroker/RequestBroker pattern from single-thread
intra-process communication to a cross-thread, cross-language (Nim ↔ C++) API surface.
All inter-thread communication uses AsyncChannel; all cross-language data exchange uses
CBOR-encoded flat buffers tagged with broker name + module context ID.

---

## Reference Repos — Pattern Summary

### AsyncChannel (`status-im/nim-async-channels`)

| Pattern | Notes |
|---|---|
| MPMC, unbounded | Wraps `Channel[T]` + `ThreadSignalPtr` to wake chronos loop |
| Chronos-only wakeup | Can only wake threads managed by a chronos dispatcher |
| Small message idiom | Post small structs/IDs/handles; keep payload in off-channel shared memory |
| Sentinel / `Opt[T]` | Used to signal shutdown |
| `open()` / `close()` | `open` allocates signaling resources; `close` after drain |
| GC safety | Deep-copy for refc; prefer manually managed `allocShared`/`deallocShared` + ptr |
| MPSC preferred usage | Single consumer = the chronos loop that owns the channel |

### Functional FFI Demo (`nim-binding-demo/libnimdemo`)

| Pattern | Notes |
|---|---|
| Separate nim thread | Nim side always owns its thread; C++ calls marshal into it |
| NimMain + GC init | Called once from C++ side; `setupForeignThreadGc` per foreign thread that calls back |
| Flat C-compatible ABI | Export only simple types (ptr, cint, cstring); no GC types cross the boundary |
| Buffer ownership | Nim allocates (`allocShared`) → passes ptr+len to C++ → C++ frees via exposed `freeBuffer` |
| Callback registration | C++ registers function pointer; nim stores it and calls from emitter thread |
| CMake + Nim static lib | nim compiled as static lib; C++ links against it |

### Event/Request-Broker (`waku/common/broker`)

| Pattern | Notes |
|---|---|
| `EventBroker[T]` | Type-parametric; defines event data shape; `listen`, `dropListener`, `emit` |
| `RequestBroker[Req, Resp]` | `Resp` optional (fire-and-forget when absent); `setProvider`, `dropProvider`, `request` |
| Macro-generated stubs | Macro on type definition expands to all interface procs |
| Registry per context | Each thread context holds a table `brokerName → handler` |
| Decoupled consumers | Broker name is the routing key; consumers register by name |

---

## Core Concepts

### Message Envelope

All inter-thread and cross-language communication uses a single envelope type:

```nim
type BrokerMessage = object
  brokerName: string        # EventBroker or RequestBroker type name
  moduleContextId: uint64   # identifies module instance
  buffer: ptr UncheckedArray[byte]
  bufferLen: int
```

Encoding: CBOR (switchable to JSON/protobuf via compile flag).
Buffer allocation: always Nim-side (`allocShared` / `deallocShared`).

### Module Context

- One **ModuleContext** per module instance, identified by a `uint64` ID.
- Holds:
  - Incoming `AsyncChannel[BrokerMessage]` (requests from outside → nim processing thread)
  - Outgoing `AsyncChannel[BrokerMessage]` (events nim → emitter thread)
  - Broker registry: `Table[string, BrokerEntry]`
  - Processing thread (chronos loop)
  - Emitter thread (chronos loop)
- Global registry: `Table[uint64, ptr ModuleContext]` protected by a `Lock` (or `RwLock`).

### Thread Roles

| Thread | Owner | Direction | Channel used |
|---|---|---|---|
| Processing thread | Nim module | inbound requests | incoming AsyncChannel |
| Emitter thread | Nim module | outbound events | outgoing AsyncChannel |
| Caller thread | C++ / foreign | initiates requests, receives events | crosses both channels |

---

## Broker Types & Macro Expansions

### EventBroker

**Definition syntax** (user writes):
```nim
EventBroker MyEvent:
  field1: int32
  field2: string
```

**Macro generates:**
- `MyEventData` object type
- `encodeCbor(d: MyEventData): (ptr byte, int)` — allocates shared buffer
- `decodeCbor(buf: ptr byte, len: int): MyEventData`
- `listen(ctx: ModuleContextId, cb: proc(d: MyEventData))`
- `dropListener(ctx: ModuleContextId, cb: ...)`
- `emit(ctx: ModuleContextId, d: MyEventData)` — encodes + pushes to outgoing channel
- Registers `"MyEvent"` → decoder dispatch in thread-local broker registry

### RequestBroker

**Definition syntax** (user writes):
```nim
RequestBroker MyRequest -> MyResult:
  sig0()                           # no-arg variant
  sig1(x: int32)
  sig2(x: int32, y: string)
```

**Macro generates:**
- `MyResultData` object (return type; absent → fire-and-forget)
- Per signature: `MyRequest_Sig0`, `MyRequest_Sig1`, `MyRequest_Sig2` record types
- Signature buffer identifiers: `"MyRequest#0"`, `"MyRequest#1"`, `"MyRequest#2"`
- `encodeSig0()`, `encodeSig1(x)`, `encodeSig2(x,y)` → buffer
- `decodeSig(buf): SigVariant` discriminated union
- `encodeResult(r: MyResultData): buffer`, `decodeResult(buf): MyResultData`
- `setProvider(ctx, handler: proc(sig: SigVariant): MyResultData)`
- `dropProvider(ctx)`
- `request(ctx, sig: SigVariant): Result[MyResultData, string]` — blocking from caller pov, queued on module thread

### Mandatory Module Lifecycle Brokers

Every module **must** define:
1. A `RequestBroker CreateModule` with at least one signature and a mandatory result type = `ptr ModuleOwner` (the module's owner object pointer).
2. A `RequestBroker DestroyModule` with a single sig taking the owner pointer, no return.

The macro enforces these exist and ties them to `ModuleContext` ctor/dtor.

---

## FFI Thread Interface (Nim-side)

Exposed C ABI (exported with `{.exportc, cdecl.}`):

```c
// Buffer lifecycle
uint8_t* nimAllocBuffer(size_t len);
void     nimFreeBuffer(uint8_t* buf);

// Module lifecycle
uint64_t nimCreateModuleContext();   // allocates threads, channels, registry
void     nimDestroyModuleContext(uint64_t ctxId);

// Synchronous-from-caller request dispatch
// Returns: 0=ok, non-zero=error; fills responseNameBuf, responseBuf
int nimRequest(uint64_t ctxId,
               const char* brokerName,
               uint8_t* reqBuf, size_t reqLen,
               char* responseNameBuf,    // caller-allocated
               uint8_t** responseBuf,    // nim allocates; caller frees
               size_t* responseLen);

// Event callback registration (called from C++ init)
void nimRegisterEventCallback(
    void (*cb)(uint64_t ctxId, const char* eventName,
               uint8_t* buf, size_t len));
```

Internal dispatcher loop (nim processing thread):
```
loop:
  msg = await incomingChannel.recv()
  entry = registry[msg.brokerName]
  if entry == nil: send error response
  else: result = entry.handler(msg)
        if result expected: send result on reply channel
```

---

## C++ Binding Layer

### Structure per module

```
ModuleHandle (cover class)
  uint64_t contextId_
  MyEventBroker events.myEvent        // EventBroker C++ wrapper
  MyRequestBroker requests.myRequest  // RequestBroker C++ wrapper
```

### EventBroker C++ wrapper

- No `emit` — listen only.
- `listen(std::function<void(MyEventData const&)>)` / `dropListener()`
- Receives dispatched calls from nim emitter thread via registered callback.
- Macro generates `MyEventData` with member-wise CBOR decoder.

### RequestBroker C++ wrapper

- Functor per signature: `operator()(args...) -> std::expected<MyResultData, std::string>`
- Internally: encode args → `nimRequest(...)` → decode result.
- `MyResultData` nested type with CBOR decoder.
- All calls are **synchronous from caller thread** (blocks until nim processes).

### Event dispatch callback (global, registered at init)

```cpp
void onNimEvent(uint64_t ctxId, const char* eventName,
                uint8_t* buf, size_t len) {
    auto& handle = globalHandleRegistry[ctxId];
    if      (strcmp(eventName,"MyEvent")==0) handle.events.myEvent.dispatch(buf,len);
    else if (...) ...
    nimFreeBuffer(buf);
}
```

---

## Race-Condition & Safety Constraints

| Concern | Mitigation |
|---|---|
| Global context registry | `RwLock` or `Lock`-protected `Table[uint64, ptr ModuleContext]` |
| Channel thread safety | AsyncChannel is MPMC — safe for multi-producer |
| GC objects crossing threads | Never. Only `ptr`+`len` via shared memory; no `string`/`seq` in messages |
| Chronos loop blocking | Caller thread blocks on `nimRequest` but nim processing thread never blocks synchronously; it awaits channel |
| Nim emitter thread GC | `setupForeignThreadGc` not needed — emitter is a nim-managed chronos thread |
| C++ calling nim from arbitrary thread | `setupForeignThreadGc` + `nimGC_setStackBottom` required per calling thread |
| Buffer double-free | Ownership rule: nim allocates → C++ uses → C++ frees via `nimFreeBuffer` |

---

## CBOR Codec Strategy

- Source of truth: broker type definition (no `.proto` or external schema).
- Macro generates `encode`/`decode` using a CBOR library (e.g. `cbor` nimble package or libcbor via FFI).
- Buffer identifier (tag in envelope) = broker class name string.
- Future: switchable via `when defined(useJson)` / `when defined(useProtobuf)` compile flags.
- Memory: always `allocShared`/`deallocShared` — never GC heap.

---

## Key Open Questions / Spec Gaps

1. **Max module instances**: is there a hard cap per `ModuleContext`? Relevant for registry sizing.
  answer: Make it a const in a single place with value of 5 for now
2. **Reply channel**: is the reply sent back on the *same* incoming `AsyncChannel` or a per-request `AsyncChannel`? Spec implies blocking caller → likely a per-request `Future`/channel pair created inline.
  answer: Yes, per-request asyncchannel is needed in order not to block cross-thread calls from C++ side. It is possible that earlier request get processed - finished - later than a simple to answer later request (due async nim processing)
3. **Event listener threading**: spec states listeners run in nim emitter thread. C++ `std::function` callbacks must be thread-safe on the C++ side.
  Answer: Yes, that's users responsibility to aware of this a make necessary step. But in case if they to any long running operation while consuming events, they only can block the emitter thread, thus they can't get next event while they are processing, it does nott affects module's processing thread.
4. **Nim GC mode**: ARC/ORC assumed (required for `allocShared` pattern to be safe); confirm `--mm:arc` or `--mm:orc`.
  answer: It would be optimal that the lib would support REFC too, examine this option. allocShared just works well with REFC as its a non-gc-ed memory.
5. **Error type**: `Result[T, E]` — which error library? `results` nimble package or custom?
  answer: Yes it's `Results` nimble package library (nim-results).
6. **Max signatures per RequestBroker**: spec says 3; confirm whether this is a hard macro constraint or a soft convention.
  answer: let it be a hard restriction, it will ease the macro code complexity, and 3 override signature must be enough for designing flexible API. 