{.push raises: [], gcsafe.}

## Compile-time CBOR codec expression generators.
##
## Shared by both ApiEventBroker and ApiRequestBroker macros.
## These procs build NimNode AST fragments for encoding/decoding
## individual fields by their type name.

import std/[macros, strutils]

proc cborEncodeExpr*(buf, val: NimNode; typeName: string): NimNode =
  ## Build a statement that encodes `val` into `buf` based on `typeName`.
  case typeName
  of "int8", "int16", "int32", "int64", "int":
    quote do: cborEncodeInt(`buf`, int64(`val`))
  of "uint8", "uint16", "uint32", "uint64", "uint":
    quote do: cborEncodeUInt(`buf`, uint64(`val`))
  of "float32":
    quote do: cborEncodeFloat32(`buf`, `val`)
  of "float64", "float":
    quote do: cborEncodeFloat64(`buf`, `val`)
  of "bool":
    quote do: cborEncodeBool(`buf`, `val`)
  of "string":
    quote do: cborEncodeText(`buf`, `val`)
  of "seq[byte]":
    quote do: cborEncodeBytes(`buf`, `val`)
  else:
    quote do: cborEncodeNull(`buf`)

proc cborDecodeExpr*(dec, dest: NimNode; typeName: string): NimNode =
  ## Build a statement that decodes from `dec` into `dest`.
  case typeName
  of "int8":   newAssignment(dest, quote do: int8(?cborDecodeInt(`dec`)))
  of "int16":  newAssignment(dest, quote do: int16(?cborDecodeInt(`dec`)))
  of "int32":  newAssignment(dest, quote do: int32(?cborDecodeInt(`dec`)))
  of "int64", "int":
               newAssignment(dest, quote do: int64(?cborDecodeInt(`dec`)))
  of "uint8":  newAssignment(dest, quote do: uint8(?cborDecodeUInt(`dec`)))
  of "uint16": newAssignment(dest, quote do: uint16(?cborDecodeUInt(`dec`)))
  of "uint32": newAssignment(dest, quote do: uint32(?cborDecodeUInt(`dec`)))
  of "uint64", "uint":
               newAssignment(dest, quote do: uint64(?cborDecodeUInt(`dec`)))
  of "float32":
               newAssignment(dest, quote do: ?cborDecodeFloat32(`dec`))
  of "float64", "float":
               newAssignment(dest, quote do: ?cborDecodeFloat64(`dec`))
  of "bool":   newAssignment(dest, quote do: ?cborDecodeBool(`dec`))
  of "string": newAssignment(dest, quote do: ?cborDecodeText(`dec`))
  of "seq[byte]":
               newAssignment(dest, quote do: ?cborDecodeBytes(`dec`))
  else:
    quote do: ?cborDecodeSkip(`dec`)

## Extract (name, type) pairs from a macro body block.
## Handles both `nnkCall` (`name: Type`) and `nnkExprColonExpr` forms.
proc extractFields*(body: NimNode): tuple[names, types: seq[NimNode]] =
  proc unwrap(n: NimNode): NimNode =
    if n.kind == nnkStmtList and n.len == 1: n[0] else: n

  for stmt in body:
    case stmt.kind
    of nnkExprColonExpr:
      result.names.add(stmt[0])
      result.types.add(unwrap(stmt[1]))
    of nnkCall:
      if stmt.len == 2:
        result.names.add(stmt[0])
        result.types.add(unwrap(stmt[1]))
    else: discard

## Generate an encode proc: `proc encodeName*(d: DataType): seq[byte]`
proc genMapEncodeProc*(procIdent, dataTypeIdent: NimNode;
                       fieldNames, fieldTypes: seq[NimNode]): NimNode =
  let bufSym = genSym(nskVar, "buf")
  let count = fieldNames.len
  var body = newStmtList()
  body.add quote do:
    var `bufSym`: seq[byte]
    cborEncodeMapLen(`bufSym`, `count`)

  for i in 0 ..< fieldNames.len:
    let key = newLit($fieldNames[i])
    let val = newDotExpr(ident("d"), fieldNames[i])
    let enc = cborEncodeExpr(bufSym, val, repr(fieldTypes[i]).strip())
    body.add quote do:
      cborEncodeText(`bufSym`, `key`)
      `enc`

  body.add quote do:
    result = `bufSym`

  let retType = newTree(nnkBracketExpr, ident("seq"), ident("byte"))
  newProc(postfix(procIdent, "*"),
    params = @[retType, newIdentDefs(ident("d"), dataTypeIdent)],
    body = body)

## Generate a decode proc: `proc decodeName*(data: openArray[byte]): Result[DataType, string]`
proc genMapDecodeProc*(procIdent, dataTypeIdent: NimNode;
                       fieldNames, fieldTypes: seq[NimNode]): NimNode =
  let decSym = genSym(nskVar, "dec")
  let resSym = genSym(nskVar, "res")
  let keySym = genSym(nskLet, "key")

  var caseStmt = newTree(nnkCaseStmt, keySym)
  for i in 0 ..< fieldNames.len:
    let dest = newDotExpr(resSym, fieldNames[i])
    let ft = repr(fieldTypes[i]).strip()
    caseStmt.add(
      newTree(nnkOfBranch, newLit($fieldNames[i]),
        newStmtList(cborDecodeExpr(decSym, dest, ft))))
  caseStmt.add(
    newTree(nnkElse,
      newStmtList(quote do: ?cborDecodeSkip(`decSym`))))

  let body = quote do:
    var `decSym` = initCborDecoder(data)
    var `resSym`: `dataTypeIdent`
    let nf = ?cborDecodeMapLen(`decSym`)
    for _ in 0 ..< nf:
      let `keySym` = ?cborDecodeText(`decSym`)
      `caseStmt`
    ok(`resSym`)

  let retType = newTree(nnkBracketExpr, ident("Result"), dataTypeIdent, ident("string"))
  newProc(postfix(procIdent, "*"),
    params = @[retType,
               newIdentDefs(ident("data"),
                 newTree(nnkBracketExpr, ident("openArray"), ident("byte")))],
    body = body)

{.pop.}
