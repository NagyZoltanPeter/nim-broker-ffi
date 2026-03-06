{.push raises: [], gcsafe.}

## ApiEventBroker — macro generating a typed, FFI-aware event broker.
##
## Usage:
##   ApiEventBroker MyEvent:
##     field1: int32
##     field2: string
##
## Generates:
##   - MyEventData              object type with exported fields
##   - MyEventListener          listener entry (id, ctxId, callback)
##   - encodeMyEvent            CBOR encoder
##   - decodeMyEvent            CBOR decoder
##   - listenMyEvent            register a listener
##   - dropListenerMyEvent      unregister by handle
##   - emitMyEvent              encode + push to outbound channel

import std/macros
import results, chronos
import ./types, ./codec_gen

export types

macro ApiEventBroker*(name: untyped; body: untyped): untyped =
  let brokerName = $name
  let (fieldNames, fieldTypes) = extractFields(body)

  # Identifiers
  let dataTN      = ident(brokerName & "Data")
  let listenerTN  = ident(brokerName & "Listener")
  let encIdent    = ident("encode" & brokerName)
  let decIdent    = ident("decode" & brokerName)
  let listenId    = ident("listen" & brokerName)
  let dropId      = ident("drop" & brokerName & "Listener")
  let emitId      = ident("emit" & brokerName)
  let regVar      = ident("g" & brokerName & "Listeners")
  let brokerLit   = newLit(brokerName)
  let fieldCount  = fieldNames.len

  result = newStmtList()

  # 1. Data object type
  var recList = newTree(nnkRecList)
  for i in 0 ..< fieldNames.len:
    recList.add(newTree(nnkIdentDefs,
      postfix(copyNimTree(fieldNames[i]), "*"),
      copyNimTree(fieldTypes[i]),
      newEmptyNode()))
  result.add(newTree(nnkTypeSection,
    newTree(nnkTypeDef,
      postfix(dataTN, "*"), newEmptyNode(),
      newTree(nnkObjectTy, newEmptyNode(), newEmptyNode(), recList))))

  # 2. CBOR encoder
  result.add(genMapEncodeProc(encIdent, dataTN, fieldNames, fieldTypes))

  # 3. CBOR decoder
  result.add(genMapDecodeProc(decIdent, dataTN, fieldNames, fieldTypes))

  # 4. Listener entry type
  let cbProcType = newTree(nnkProcTy,
    newTree(nnkFormalParams, newEmptyNode(),
      newTree(nnkIdentDefs, ident("ctxId"), ident("uint64"), newEmptyNode()),
      newTree(nnkIdentDefs, ident("d"), dataTN, newEmptyNode())),
    newTree(nnkPragma, ident("gcsafe")))

  var listRecList = newTree(nnkRecList)
  listRecList.add(newTree(nnkIdentDefs, postfix(ident("id"), "*"), ident("uint64"), newEmptyNode()))
  listRecList.add(newTree(nnkIdentDefs, postfix(ident("ctxId"), "*"), ident("uint64"), newEmptyNode()))
  listRecList.add(newTree(nnkIdentDefs, postfix(ident("callback"), "*"), cbProcType, newEmptyNode()))

  result.add(newTree(nnkTypeSection,
    newTree(nnkTypeDef,
      postfix(listenerTN, "*"), newEmptyNode(),
      newTree(nnkObjectTy, newEmptyNode(), newEmptyNode(), listRecList))))

  # 5. Thread-local listener registry
  let seqOfListener = newTree(nnkBracketExpr, ident("seq"), listenerTN)
  result.add(newTree(nnkVarSection,
    newTree(nnkIdentDefs,
      newTree(nnkPragmaExpr, regVar, newTree(nnkPragma, ident("threadvar"))),
      seqOfListener, newEmptyNode())))

  # 6. listen proc
  let listenCtx = genSym(nskParam, "ctxId")
  let listenCb  = genSym(nskParam, "cb")
  let listenRet = newTree(nnkBracketExpr, ident("Result"), ident("ListenerHandle"), ident("string"))

  var listenBody = newStmtList()
  listenBody.add quote do:
    if `listenCb`.isNil:
      return err("listen" & `brokerLit` & ": nil callback")
    var maxId = 0'u64
    for e in `regVar`:
      if e.id > maxId: maxId = e.id
    let newId = maxId + 1
    `regVar`.add(`listenerTN`(id: newId, ctxId: `listenCtx`, callback: `listenCb`))
    ok(ListenerHandle(newId))

  result.add(newProc(postfix(listenId, "*"),
    params = @[listenRet,
      newIdentDefs(listenCtx, ident("uint64")),
      newIdentDefs(listenCb, cbProcType)],
    body = listenBody))

  # 7. dropListener proc
  let dropCtx    = genSym(nskParam, "ctxId")
  let dropHandle = genSym(nskParam, "handle")
  var dropBody = newStmtList()
  dropBody.add quote do:
    var i = 0
    while i < `regVar`.len:
      if `regVar`[i].id == uint64(`dropHandle`) and
         `regVar`[i].ctxId == `dropCtx`:
        `regVar`.del(i)
      else:
        inc i

  result.add(newProc(postfix(dropId, "*"),
    params = @[newEmptyNode(),
      newIdentDefs(dropCtx, ident("uint64")),
      newIdentDefs(dropHandle, ident("ListenerHandle"))],
    body = dropBody))

  # 8. emit proc
  let emitCtx = genSym(nskParam, "ctxId")
  let emitD   = genSym(nskParam, "d")
  var emitBody = newStmtList()
  emitBody.add quote do:
    # Deliver to local Nim-side listeners synchronously
    for entry in `regVar`:
      if entry.ctxId == `emitCtx` and not entry.callback.isNil:
        entry.callback(`emitCtx`, `emitD`)
    # Encode and forward to outbound channel for C++ listeners
    let encoded = `encIdent`(`emitD`)
    if encoded.len > 0:
      let (sharedBuf, sharedLen) = seqToShared(encoded)
      var env = Envelope(
        kind:   ekEvent,
        ctxId:  `emitCtx`,
        buf:    sharedBuf,
        bufLen: sharedLen)
      env.setTag(`brokerLit`)
      nimBrokerEmitEvent(env)

  result.add(newProc(postfix(emitId, "*"),
    params = @[newEmptyNode(),
      newIdentDefs(emitCtx, ident("uint64")),
      newIdentDefs(emitD, dataTN)],
    body = emitBody))

{.pop.}
