{.push raises: [], gcsafe.}

## Dispatcher — processing and emitter loops for each ModuleContext.
##
## Processing loop: reads inbound Envelopes, dispatches to registered
## broker handlers, sends responses via SyncReplySlot.
##
## Emitter loop: reads outbound Envelopes and forwards to the global
## C++ event callback.

import std/[tables, strutils, atomics]
import chronos
import asyncchannels
import results
import ../serialization/envelope
import ../broker/types

export results, envelope, types

# ── Broker handler registry ─────────────────────────────────────────────

type
  BrokerHandlerProc* =
    proc(ctxId: uint64; sigIdx: int;
         data: openArray[byte]): Result[seq[byte], string] {.gcsafe, raises: [].}

  BrokerEntry* = object
    name*:    string
    handler*: BrokerHandlerProc

  BrokerRegistry* = object
    entries*: Table[string, BrokerEntry]

proc register*(reg: var BrokerRegistry; name: string; handler: BrokerHandlerProc) =
  reg.entries[name] = BrokerEntry(name: name, handler: handler)

proc unregister*(reg: var BrokerRegistry; name: string) =
  reg.entries.del(name)

# ── Global event callback ───────────────────────────────────────────────

var gEventCallback* {.global.}: GlobalEventCallback = nil

proc setGlobalEventCallback*(cb: GlobalEventCallback) =
  gEventCallback = cb

# ── Reply helpers ────────────────────────────────────────────────────────

proc sendReply(slot: ptr SyncReplySlot; tag: string; data: seq[byte]) =
  if slot.isNil: return
  slot[].response = Envelope(kind: ekResponse)
  slot[].response.setTag(tag)
  if data.len > 0:
    let (p, n) = seqToShared(data)
    slot[].response.buf    = p
    slot[].response.bufLen = n
  slot[].ready.store(true)
  discard slot[].signal.fireSync()

proc sendError(slot: ptr SyncReplySlot; msg: string) =
  if slot.isNil: return
  var env = Envelope(kind: ekError)
  env.setTag(msg[0 ..< min(msg.len, 127)])
  slot[].response = env
  slot[].ready.store(true)
  discard slot[].signal.fireSync()

# ── Processing loop ─────────────────────────────────────────────────────

type ProcessingArgs* = object
  inbound*:  ptr AsyncChannel[Envelope]
  registry*: ptr BrokerRegistry
  ctxId*:    uint64

proc runProcessingLoop*(args: ptr ProcessingArgs) {.async.} =
  while true:
    let env = await args.inbound.recv()
    case env.kind
    of ekShutdown:
      break

    of ekRequest:
      let rawTag = env.getTag()
      var brokerBase = rawTag
      var sigIdx = 0
      let hashPos = rawTag.rfind('#')
      if hashPos >= 0:
        brokerBase = rawTag[0 ..< hashPos]
        try:    sigIdx = parseInt(rawTag[hashPos + 1 ..< rawTag.len])
        except ValueError: sigIdx = 0

      if brokerBase notin args.registry[].entries:
        let msg = "no handler for '" & brokerBase & "'"
        if env.syncSlot != nil: sendError(env.syncSlot, msg)
        freeSharedBuffer(env.buf)
        continue

      let entry = args.registry[].entries[brokerBase]
      let data =
        if env.buf != nil: sharedToSeq(env.buf, env.bufLen)
        else: @[]
      freeSharedBuffer(env.buf)

      let res = entry.handler(args.ctxId, sigIdx, data)
      if env.syncSlot != nil:
        if res.isErr(): sendError(env.syncSlot, res.error)
        else:           sendReply(env.syncSlot, brokerBase, res.value)

    of ekEvent:
      let tag = env.getTag()
      if tag in args.registry[].entries:
        let entry = args.registry[].entries[tag]
        let data =
          if env.buf != nil: sharedToSeq(env.buf, env.bufLen)
          else: @[]
        discard entry.handler(args.ctxId, 0, data)
      freeSharedBuffer(env.buf)

    else:
      freeSharedBuffer(env.buf)

proc processingThread*(args: ptr ProcessingArgs) {.thread.} =
  try:
    waitFor runProcessingLoop(args)
  except CatchableError:
    discard

# ── Emitter loop ─────────────────────────────────────────────────────────

type EmitterArgs* = object
  outbound*: ptr AsyncChannel[Envelope]
  ctxId*:    uint64

proc runEmitterLoop*(args: ptr EmitterArgs) {.async.} =
  while true:
    let env = await args.outbound.recv()
    case env.kind
    of ekShutdown:
      break

    of ekEvent:
      if not gEventCallback.isNil and env.buf != nil:
        let tag = env.getTag()
        # Ownership transfers to C++ — it must call nimbroker_free.
        gEventCallback(args.ctxId, cstring(tag),
                        cast[ptr byte](env.buf), csize_t(env.bufLen))
      else:
        freeSharedBuffer(env.buf)

    else:
      freeSharedBuffer(env.buf)

proc emitterThread*(args: ptr EmitterArgs) {.thread.} =
  try:
    waitFor runEmitterLoop(args)
  except CatchableError:
    discard

{.pop.}
