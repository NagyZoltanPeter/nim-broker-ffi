{.push raises: [], gcsafe.}

## FFI export layer — flat C ABI surface for C++ consumers.
##
## Naming:     nimbroker_<action>
## Error:      cint return (0=ok), error string via out-params.
##             Error strings are allocShared; caller frees via nimbroker_free.

import std/[atomics, strutils]
import results, chronos
import asyncchannels
import ./buffer
import ../module/module_context
import ../broker/dispatcher

export buffer

const
  NIMBROKER_OK*   = 0.cint
  NIMBROKER_ERR*  = 1.cint

# ── NimMain entry ────────────────────────────────────────────────────────

proc nimBrokerNimMain() {.importc: "nimBrokerNimMain".}

var gInitialized: Atomic[bool]

proc nimbroker_init*(): cint {.exportc, cdecl, dynlib.} =
  var expected = false
  if gInitialized.compareExchange(expected, true):
    nimBrokerNimMain()
    when declared(setupForeignThreadGc):
      setupForeignThreadGc()
    initRegistry()
  NIMBROKER_OK

proc nimbroker_teardown*(): cint {.exportc, cdecl, dynlib.} =
  NIMBROKER_OK

# ── Error helper ─────────────────────────────────────────────────────────

proc writeErr(dst: ptr cstring; dstLen: ptr cint; msg: string) {.inline.} =
  if dst.isNil: return
  let p = cast[cstring](allocShared0(msg.len + 1))
  if not p.isNil and msg.len > 0:
    copyMem(p, unsafeAddr msg[0], msg.len)
  dst[] = p
  if not dstLen.isNil: dstLen[] = cint(msg.len)

# ── Module lifecycle ─────────────────────────────────────────────────────

proc nimbroker_module_create*(
    errMsg: ptr cstring = nil;
    errLen: ptr cint = nil
): uint64 {.exportc, cdecl, dynlib.} =
  let res = createModuleContext()
  if res.isErr():
    writeErr(errMsg, errLen, res.error)
    return 0
  let ctx = res.value
  let startRes = startModuleContext(ctx)
  if startRes.isErr():
    destroyModuleContext(ctx)
    writeErr(errMsg, errLen, startRes.error)
    return 0
  ctx[].id

proc nimbroker_module_destroy*(ctxId: uint64): cint {.exportc, cdecl, dynlib.} =
  let p = lookupSlot(ctxId)
  if p.isNil: return NIMBROKER_ERR
  destroyModuleContext(cast[ptr ModuleContext](p))
  NIMBROKER_OK

# ── Request dispatch ─────────────────────────────────────────────────────

proc nimbroker_request*(
    ctxId:       uint64;
    brokerName:  cstring;
    reqBuf:      ptr byte;
    reqLen:      cint;
    respNameBuf: ptr cchar;
    respBuf:     ptr ptr byte;
    respLen:     ptr cint;
    errMsg:      ptr cstring = nil;
    errLen:      ptr cint = nil
): cint {.exportc, cdecl, dynlib.} =
  let p = lookupSlot(ctxId)
  if p.isNil:
    writeErr(errMsg, errLen, "nimbroker_request: unknown context")
    return NIMBROKER_ERR

  let ctx = cast[ptr ModuleContext](p)
  let name = $brokerName

  var baseName = name
  var sigIdx = 0
  let h = name.rfind('#')
  if h >= 0:
    baseName = name[0 ..< h]
    try:    sigIdx = parseInt(name[h + 1 ..< name.len])
    except: sigIdx = 0

  let data: seq[byte] =
    if reqBuf != nil and reqLen > 0:
      var s = newSeq[byte](reqLen)
      copyMem(addr s[0], reqBuf, reqLen)
      s
    else: @[]

  let res = dispatchRequest(ctx, baseName, sigIdx, data)
  if res.isErr():
    writeErr(errMsg, errLen, res.error)
    return NIMBROKER_ERR

  let (rName, rData) = res.value

  if respNameBuf != nil:
    let n = min(rName.len, 127)
    if n > 0: copyMem(respNameBuf, unsafeAddr rName[0], n)
    cast[ptr array[128, cchar]](respNameBuf)[][n] = '\0'

  if respBuf != nil and rData.len > 0:
    let p = cast[ptr byte](allocShared(rData.len))
    copyMem(p, unsafeAddr rData[0], rData.len)
    respBuf[] = p
    if respLen != nil: respLen[] = cint(rData.len)
  else:
    if respBuf != nil: respBuf[] = nil
    if respLen != nil: respLen[] = 0

  NIMBROKER_OK

# ── Event emission ───────────────────────────────────────────────────────

proc nimbroker_event_emit*(
    ctxId: uint64; brokerName: cstring;
    data: ptr byte; dataLen: cint
): cint {.exportc, cdecl, dynlib.} =
  let p = lookupSlot(ctxId)
  if p.isNil: return NIMBROKER_ERR
  let ctx = cast[ptr ModuleContext](p)
  let name = $brokerName

  let (sharedBuf, sharedLen) =
    if data != nil and dataLen > 0:
      let q = cast[ptr UncheckedArray[byte]](allocShared(int(dataLen)))
      copyMem(q, data, int(dataLen))
      (q, int(dataLen))
    else: (nil, 0)

  var env = Envelope(kind: ekEvent, ctxId: ctxId,
                     buf: sharedBuf, bufLen: sharedLen)
  env.setTag(name)
  ctx[].outbound.sendSync(env)
  NIMBROKER_OK

# ── Event callback registration ─────────────────────────────────────────

proc nimbroker_register_event_callback*(
    cb: GlobalEventCallback
): cint {.exportc, cdecl, dynlib.} =
  setGlobalEventCallback(cb)
  NIMBROKER_OK

# ── Handler registration ────────────────────────────────────────────────

proc nimbroker_register_handler*(
    ctxId: uint64; brokerName: cstring;
    handler: BrokerHandlerProc
): cint {.exportc, cdecl, dynlib.} =
  let p = lookupSlot(ctxId)
  if p.isNil: return NIMBROKER_ERR
  let ctx = cast[ptr ModuleContext](p)
  registerBrokerHandler(ctx, $brokerName, handler)
  NIMBROKER_OK

{.pop.}
