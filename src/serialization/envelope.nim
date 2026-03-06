{.push raises: [], gcsafe.}

## Envelope — the universal message container for all inter-thread
## and cross-language communication.
##
## Every AsyncChannel in this library carries Envelope values.
## Fields are either plain values or raw pointers into allocShared
## memory — never GC-tracked references.

import std/atomics
import chronos
import chronos/threadsync
import results

export results

# ── Envelope kinds ───────────────────────────────────────────────────────

type
  EnvelopeKind* = enum
    ekRequest    ## Inbound: external caller -> Nim handler
    ekEvent      ## Outbound: Nim module -> emitter thread
    ekResponse   ## Reply from handler back to caller
    ekError      ## Error response (error text in brokerName)
    ekShutdown   ## Sentinel to stop dispatch loops

# ── Synchronous reply slot ───────────────────────────────────────────────
#
# External (C++) callers block on this slot while the Nim processing
# thread handles their request.  The slot is allocated in shared memory,
# filled by the dispatcher, and signalled via ThreadSignalPtr.

type
  SyncReplySlot* = object
    response*:      Envelope
    ready*:         Atomic[bool]
    signal*:        ThreadSignalPtr

  Envelope* = object
    kind*:      EnvelopeKind
    tag*:       array[128, char]      ## Zero-terminated broker identifier
    sigIndex*:  int8                  ## Request signature variant (0..2)
    ctxId*:     uint64                ## Source/target module context
    buf*:       ptr UncheckedArray[byte]
    bufLen*:    int
    syncSlot*:  ptr SyncReplySlot     ## Non-nil = blocking request

# ── Tag helpers ──────────────────────────────────────────────────────────

proc setTag*(env: var Envelope; name: string) {.inline.} =
  let n = min(name.len, env.tag.high)
  for i in 0 ..< n: env.tag[i] = name[i]
  env.tag[n] = '\0'

proc getTag*(env: Envelope): string {.inline.} =
  var i = 0
  while i < env.tag.len and env.tag[i] != '\0':
    result.add(env.tag[i]); inc i

# ── Factory helpers ──────────────────────────────────────────────────────

proc shutdownEnvelope*(): Envelope =
  Envelope(kind: ekShutdown)

# ── SyncReplySlot lifecycle ──────────────────────────────────────────────

proc newSyncReplySlot*(): ptr SyncReplySlot =
  result = createShared(SyncReplySlot)
  result[].ready.store(false)
  let sig = ThreadSignalPtr.new()
  if sig.isOk():
    result[].signal = sig.value
  else:
    freeShared(result)
    result = nil

proc destroySyncReplySlot*(slot: ptr SyncReplySlot) =
  if slot.isNil: return
  if not slot[].signal.isNil:
    discard slot[].signal.close()
  freeShared(slot)

proc waitForReply*(slot: ptr SyncReplySlot;
                   timeout = chronos.seconds(30)): bool =
  ## Block calling thread until the slot is filled or timeout elapses.
  if slot[].ready.load(): return true
  let r = slot[].signal.waitSync(timeout)
  if r.isErr(): return false
  r.value()

{.pop.}
