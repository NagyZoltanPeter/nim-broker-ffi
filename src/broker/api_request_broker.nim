{.push raises: [], gcsafe.}

## ApiRequestBroker — macro generating a typed, FFI-aware request broker.
##
## Usage:
##   ApiRequestBroker MyRequest -> MyResult:
##     sig0()
##     sig1(x: int32)
##     sig2(x: int32, y: string)
##
## Generates:
##   - Per-signature data types:   MyRequest_Sig0Data, ...
##   - SigVariant discriminated union
##   - CBOR encode/decode per signature
##   - Result encode/decode (when result type is provided)
##   - setProviderMyRequest / dropProviderMyRequest
##   - dispatchMyRequest    (processing loop calls this)

import std/macros
import results, chronos
import ./types, ./codec_gen

export types

# ── Signature parsing ────────────────────────────────────────────────────

type SigDef = object
  names: seq[NimNode]
  types: seq[NimNode]

proc parseSigs(body: NimNode): seq[SigDef] =
  for stmt in body:
    case stmt.kind
    of nnkCall, nnkCommand, nnkObjConstr:
      var sig: SigDef
      for i in 1 ..< stmt.len:
        let arg = stmt[i]
        case arg.kind
        of nnkExprColonExpr:
          sig.names.add(arg[0]); sig.types.add(arg[1])
        of nnkIdentDefs:
          for j in 0 ..< arg.len - 2: sig.names.add(arg[j])
          sig.types.add(arg[^2])
        else: discard
      result.add(sig)
    else: discard
  if result.len == 0:
    result.add(SigDef())  # auto no-arg signature

# ── The macro ────────────────────────────────────────────────────────────

macro ApiRequestBroker*(nameAndResult: untyped; body: untyped): untyped =
  # Parse name and optional result type
  var brokerName, resultTypeName: string
  if nameAndResult.kind == nnkIdent:
    brokerName = $nameAndResult
  elif nameAndResult.kind == nnkInfix and $nameAndResult[0] == "->":
    brokerName     = $nameAndResult[1]
    resultTypeName = $nameAndResult[2]
  else:
    error("ApiRequestBroker: expected `Name` or `Name -> ResultType`", nameAndResult)

  let hasResult = resultTypeName.len > 0
  let sigs = parseSigs(body)

  if sigs.len > 3:
    error("ApiRequestBroker: max 3 signatures (got " & $sigs.len & ")", body)

  # Derived identifiers
  let resultTypeId   = if hasResult: ident(resultTypeName) else: ident("void")
  let encResultId    = ident("encode" & brokerName & "Result")
  let decResultId    = ident("decode" & brokerName & "Result")
  let setProvId      = ident("setProvider" & brokerName)
  let dropProvId     = ident("dropProvider" & brokerName)
  let dispatchId     = ident("dispatch" & brokerName)
  let providerVar    = ident("g" & brokerName & "Provider")
  let variantTypeId  = ident(brokerName & "SigVariant")
  let kindTypeId     = ident(brokerName & "SigKind")
  let brokerLit      = newLit(brokerName)

  result = newStmtList()

  # 1. Per-signature data types
  var sigDataTypes: seq[NimNode]
  for i, sig in sigs:
    let sdtName = ident(brokerName & "_Sig" & $i & "Data")
    sigDataTypes.add(sdtName)
    let exported = postfix(ident(brokerName & "_Sig" & $i & "Data"), "*")
    if sig.names.len == 0:
      result.add quote do:
        type `exported` = object
    else:
      var recList = newTree(nnkRecList)
      for j in 0 ..< sig.names.len:
        recList.add(newTree(nnkIdentDefs,
          postfix(copyNimTree(sig.names[j]), "*"),
          copyNimTree(sig.types[j]),
          newEmptyNode()))
      result.add(newTree(nnkTypeSection,
        newTree(nnkTypeDef, exported, newEmptyNode(),
          newTree(nnkObjectTy, newEmptyNode(), newEmptyNode(), recList))))

  # 2. SigVariant discriminated union
  var kindEnum = newTree(nnkEnumTy, newEmptyNode())
  for i in 0 ..< sigs.len:
    kindEnum.add(ident("sk" & brokerName & $i))

  var recCase = newTree(nnkRecCase,
    newTree(nnkIdentDefs, postfix(ident("kind"), "*"), kindTypeId, newEmptyNode()))
  for i in 0 ..< sigs.len:
    recCase.add(newTree(nnkOfBranch, ident("sk" & brokerName & $i),
      newTree(nnkRecList,
        newTree(nnkIdentDefs,
          postfix(ident("sig" & $i), "*"), sigDataTypes[i], newEmptyNode()))))

  result.add(newTree(nnkTypeSection,
    newTree(nnkTypeDef, postfix(kindTypeId, "*"), newEmptyNode(), kindEnum),
    newTree(nnkTypeDef, postfix(variantTypeId, "*"), newEmptyNode(),
      newTree(nnkObjectTy, newEmptyNode(), newEmptyNode(),
        newTree(nnkRecList, recCase)))))

  # 3. Encode/decode per signature
  for i, sig in sigs:
    let encP = ident("encode" & brokerName & "Sig" & $i)
    let decP = ident("decode" & brokerName & "Sig" & $i)
    result.add(genMapEncodeProc(encP, sigDataTypes[i], sig.names, sig.types))
    result.add(genMapDecodeProc(decP, sigDataTypes[i], sig.names, sig.types))

  # 4. Result encode/decode (when hasResult)
  if hasResult:
    result.add quote do:
      proc `encResultId`*(r: `resultTypeId`): seq[byte] =
        var buf: seq[byte]
        cborEncodeMapLen(buf, 1)
        cborEncodeText(buf, "result")
        when compiles(r.encodeAsCbor()):
          buf.add(r.encodeAsCbor())
        else:
          cborEncodeNull(buf)
        buf

    result.add quote do:
      proc `decResultId`*(data: openArray[byte]): Result[`resultTypeId`, string] =
        var dec = initCborDecoder(data)
        var res: `resultTypeId`
        let nf = ?cborDecodeMapLen(dec)
        for _ in 0 ..< nf:
          let key = ?cborDecodeText(dec)
          case key
          of "result":
            when compiles(res.decodeFromCbor(dec)):
              ?res.decodeFromCbor(dec)
            else:
              ?cborDecodeSkip(dec)
          else:
            ?cborDecodeSkip(dec)
        ok(res)

  # 5. Provider storage (thread-local)
  let providerType =
    if hasResult:
      quote do:
        proc(ctxId: uint64; sig: `variantTypeId`): Result[`resultTypeId`, string] {.gcsafe.}
    else:
      quote do:
        proc(ctxId: uint64; sig: `variantTypeId`) {.gcsafe.}

  result.add quote do:
    var `providerVar` {.threadvar.}: `providerType`

  result.add quote do:
    proc `setProvId`*(handler: `providerType`): Result[void, string] =
      if not `providerVar`.isNil:
        return err("setProvider" & `brokerLit` & ": already registered")
      `providerVar` = handler
      ok()

  result.add quote do:
    proc `dropProvId`*() =
      `providerVar` = nil

  # 6. Dispatch proc (called by processing loop)
  let dCtx  = genSym(nskParam, "ctxId")
  let dSig  = genSym(nskParam, "sigIdx")
  let dData = genSym(nskParam, "data")

  var dispatchCase = newTree(nnkCaseStmt, dSig)
  for i, sig in sigs:
    let decP    = ident("decode" & brokerName & "Sig" & $i)
    let kindVal = ident("sk" & brokerName & $i)
    let sigFld  = ident("sig" & $i)
    let decArgs = genSym(nskLet, "args")
    let sv      = genSym(nskLet, "sv")

    var branch = newStmtList()
    branch.add quote do:
      let `decArgs` = `decP`(`dData`)
      if `decArgs`.isErr():
        return err("dispatch " & `brokerLit` & "#" & $`i` & ": " & `decArgs`.error)
      let `sv` = `variantTypeId`(kind: `kindVal`, `sigFld`: `decArgs`.value)

    if hasResult:
      branch.add quote do:
        if `providerVar`.isNil:
          return err("dispatch " & `brokerLit` & ": no provider")
        let r = `providerVar`(`dCtx`, `sv`)
        if r.isErr(): return err(r.error)
        return ok(`encResultId`(r.value))
    else:
      branch.add quote do:
        if not `providerVar`.isNil:
          `providerVar`(`dCtx`, `sv`)
        return ok(newSeq[byte]())

    dispatchCase.add(newTree(nnkOfBranch, newLit(i), branch))

  dispatchCase.add(newTree(nnkElse, newStmtList(
    quote do: return err("dispatch " & `brokerLit` & ": unknown sig " & $`dSig`))))

  result.add quote do:
    proc `dispatchId`*(`dCtx`: uint64; `dSig`: int;
                       `dData`: openArray[byte]): Result[seq[byte], string] =
      `dispatchCase`

{.pop.}
