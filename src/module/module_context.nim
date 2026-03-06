{.push raises: [], gcsafe.}

## ModuleContext — per-module state: channels, threads, broker registry.
##
## Lifecycle:  create -> start -> (use) -> stop -> destroy
##
## Allocated with createShared so any thread can access it.

import std/atomics
import chronos
import asyncchannels
import results

import ../serialization/envelope
import ../broker/dispatcher
import ../broker/types
import ./registry

export results, envelope, dispatcher, registry

const ChannelCapacity* = 256

type
  ModuleContext* = object
    id*:       uint64
    inbound*:  AsyncChannel[Envelope]
    outbound*: AsyncChannel[Envelope]
    registry*: BrokerRegistry
    procThread*:    Thread[ptr ProcessingArgs]
    emitThread*:    Thread[ptr EmitterArgs]
    procArgs*:      ptr ProcessingArgs
    emitArgs*:      ptr EmitterArgs
    running*:       Atomic[bool]

# ── Install the global emit hook ─────────────────────────────────────────

proc emitHookImpl(env: Envelope) {.gcsafe, raises: [].} =
  let p = lookupSlot(env.ctxId)
  if p.isNil: return
  let ctx = cast[ptr ModuleContext](p)
  ctx[].outbound.sendSync(env)

gEmitHook = emitHookImpl

# ── Lifecycle ────────────────────────────────────────────────────────────

proc createModuleContext*(): Result[ptr ModuleContext, string] =
  initRegistry()
  let ctx = createShared(ModuleContext)

  var r = ctx[].inbound.open()
  if r.isErr():
    freeShared(ctx)
    return err("createModuleContext: inbound channel: " & r.error)

  r = ctx[].outbound.open()
  if r.isErr():
    ctx[].inbound.close()
    freeShared(ctx)
    return err("createModuleContext: outbound channel: " & r.error)

  ctx[].procArgs = createShared(ProcessingArgs)
  ctx[].emitArgs = createShared(EmitterArgs)

  let regRes = allocSlot(ctx)
  if regRes.isErr():
    ctx[].inbound.close()
    ctx[].outbound.close()
    freeShared(ctx[].procArgs)
    freeShared(ctx[].emitArgs)
    freeShared(ctx)
    return err(regRes.error)

  ctx[].id = regRes.value
  ctx[].running.store(false)
  ok(ctx)

proc startModuleContext*(ctx: ptr ModuleContext): Result[void, string] =
  if ctx[].running.load():
    return err("startModuleContext: already running")

  ctx[].procArgs[] = ProcessingArgs(
    inbound:  addr ctx[].inbound,
    registry: addr ctx[].registry,
    ctxId:    ctx[].id)

  ctx[].emitArgs[] = EmitterArgs(
    outbound: addr ctx[].outbound,
    ctxId:    ctx[].id)

  ctx[].running.store(true)
  try:
    createThread(ctx[].procThread, processingThread, ctx[].procArgs)
    createThread(ctx[].emitThread, emitterThread, ctx[].emitArgs)
  except Exception as e:
    ctx[].running.store(false)
    return err("startModuleContext: " & e.msg)
  ok()

proc stopModuleContext*(ctx: ptr ModuleContext) =
  if not ctx[].running.load(): return
  ctx[].running.store(false)
  ctx[].inbound.sendSync(shutdownEnvelope())
  ctx[].outbound.sendSync(shutdownEnvelope())
  joinThread(ctx[].procThread)
  joinThread(ctx[].emitThread)

proc destroyModuleContext*(ctx: ptr ModuleContext) =
  stopModuleContext(ctx)
  freeSlot(ctx[].id)
  ctx[].inbound.close()
  ctx[].outbound.close()
  freeShared(ctx[].procArgs)
  freeShared(ctx[].emitArgs)
  freeShared(ctx)

proc registerBrokerHandler*(ctx: ptr ModuleContext;
                             name: string; handler: BrokerHandlerProc) =
  ctx[].registry.register(name, handler)

# ── Synchronous request dispatch (FFI entry point) ───────────────────────

proc dispatchRequest*(ctx: ptr ModuleContext;
                      brokerName: string; sigIdx: int;
                      data: openArray[byte];
                      timeout = chronos.seconds(30)
                     ): Result[tuple[name: string, data: seq[byte]], string] =
  let slot = newSyncReplySlot()
  if slot.isNil:
    return err("dispatchRequest: cannot create reply slot")

  let (sharedBuf, sharedLen) = seqToShared(@data)
  var env = Envelope(
    kind:     ekRequest,
    sigIndex: int8(sigIdx),
    ctxId:    ctx[].id,
    buf:      sharedBuf,
    bufLen:   sharedLen,
    syncSlot: slot)
  env.setTag(brokerName & "#" & $sigIdx)

  ctx[].inbound.sendSync(env)

  if not waitForReply(slot, timeout):
    destroySyncReplySlot(slot)
    return err("dispatchRequest: timeout")

  let resp = slot[].response
  defer: destroySyncReplySlot(slot)

  if resp.kind == ekError:
    let msg = resp.getTag()
    freeSharedBuffer(resp.buf)
    return err(msg)

  let respData =
    if resp.buf != nil:
      let d = sharedToSeq(resp.buf, resp.bufLen)
      freeSharedBuffer(resp.buf)
      d
    else: @[]

  ok((name: resp.getTag(), data: respData))

{.pop.}
