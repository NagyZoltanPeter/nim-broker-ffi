{.push raises: [], gcsafe.}

## Shared types used across the broker library and FFI layer.

import results
import ../serialization/[cbor, envelope]

export cbor, envelope, results

# ── allocShared buffer utilities ─────────────────────────────────────────

proc seqToShared*(src: seq[byte]): tuple[buf: ptr UncheckedArray[byte], len: int] =
  ## Copy a GC seq into allocShared memory. Caller frees via freeSharedBuffer.
  if src.len == 0: return (nil, 0)
  let p = cast[ptr UncheckedArray[byte]](allocShared(src.len))
  copyMem(p, unsafeAddr src[0], src.len)
  (p, src.len)

proc freeSharedBuffer*(buf: ptr UncheckedArray[byte]) {.inline.} =
  if not buf.isNil: deallocShared(buf)

proc sharedToSeq*(buf: ptr UncheckedArray[byte]; len: int): seq[byte] =
  ## Deep-copy shared buffer into a GC seq.
  result = newSeq[byte](len)
  if len > 0 and not buf.isNil:
    copyMem(addr result[0], buf, len)

# ── Handle types ─────────────────────────────────────────────────────────

type
  ListenerHandle* = distinct uint64
  ProviderHandle* = distinct uint64

proc `==`*(a, b: ListenerHandle): bool {.borrow.}
proc `==`*(a, b: ProviderHandle): bool {.borrow.}

# ── C-compatible callback types ──────────────────────────────────────────

type
  GlobalEventCallback* =
    proc(ctxId: uint64; eventName: cstring;
         buf: ptr byte; len: csize_t) {.cdecl, gcsafe, raises: [].}

# ── Emit hook ────────────────────────────────────────────────────────────
#
# Macro-generated emit procs call nimBrokerEmitEvent.
# module_context.nim installs the real implementation via gEmitHook.
# Tests that skip channel dispatch leave it nil.

var gEmitHook*: proc(env: Envelope) {.gcsafe, raises: [].}

proc nimBrokerEmitEvent*(env: Envelope) {.inline.} =
  {.cast(gcsafe).}:
    if not gEmitHook.isNil:
      gEmitHook(env)

{.pop.}
