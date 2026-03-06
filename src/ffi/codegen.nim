## C++ stub code generator — produces header/source for C++ broker wrappers.
##
## Used by the Tier-2 nimble codegen task. Maps Nim types to C++ types
## and generates CBOR encode/decode snippets for each broker.

import std/[strutils, os]

# ── Nim -> C++ type mapping ──────────────────────────────────────────────

proc nimToCpp*(t: string): string =
  case t
  of "int8":            "int8_t"
  of "int16":           "int16_t"
  of "int32":           "int32_t"
  of "int64", "int":    "int64_t"
  of "uint8":           "uint8_t"
  of "uint16":          "uint16_t"
  of "uint32":          "uint32_t"
  of "uint64", "uint":  "uint64_t"
  of "float32":         "float"
  of "float64", "float":"double"
  of "bool":            "bool"
  of "string":          "std::string"
  of "seq[byte]":       "std::vector<uint8_t>"
  else: t

# ── C++ CBOR decode expression ───────────────────────────────────────────

proc cppDecodeExpr*(field, nimType: string): string =
  let cpp = nimToCpp(nimType)
  case nimType
  of "int8","int16","int32","int64","int":
    "result." & field & " = static_cast<" & cpp & ">(nim_cbor::decodeInt(dec));"
  of "uint8","uint16","uint32","uint64","uint":
    "result." & field & " = static_cast<" & cpp & ">(nim_cbor::decodeUInt(dec));"
  of "float32","float64","float":
    "result." & field & " = static_cast<" & cpp & ">(nim_cbor::decodeFloat(dec));"
  of "bool":
    "result." & field & " = nim_cbor::decodeBool(dec);"
  of "string":
    "result." & field & " = nim_cbor::decodeText(dec);"
  of "seq[byte]":
    "result." & field & " = nim_cbor::decodeBytes(dec);"
  else:
    "nim_cbor::skip(dec); // unknown: " & nimType

proc cppEncodeExpr*(field, nimType: string): string =
  case nimType
  of "int8","int16","int32","int64","int":
    "nim_cbor::encodeInt(buf, static_cast<int64_t>(args." & field & "));"
  of "uint8","uint16","uint32","uint64","uint":
    "nim_cbor::encodeUInt(buf, static_cast<uint64_t>(args." & field & "));"
  of "float32":
    "nim_cbor::encodeFloat32(buf, args." & field & ");"
  of "float64","float":
    "nim_cbor::encodeFloat64(buf, args." & field & ");"
  of "bool":
    "nim_cbor::encodeBool(buf, args." & field & ");"
  of "string":
    "nim_cbor::encodeText(buf, args." & field & ");"
  of "seq[byte]":
    "nim_cbor::encodeBytes(buf, args." & field & ");"
  else:
    "nim_cbor::encodeNull(buf); // unknown: " & field

# ── Spec types for code generation ───────────────────────────────────────

type
  EventSpec* = object
    name*:       string
    fieldNames*: seq[string]
    fieldTypes*: seq[string]

  SigSpec* = object
    paramNames*: seq[string]
    paramTypes*: seq[string]

  RequestSpec* = object
    name*:       string
    resultType*: string
    sigs*:       seq[SigSpec]

# ── Generate files ───────────────────────────────────────────────────────

proc writeGeneratedFiles*(outDir: string;
                          events: seq[EventSpec];
                          requests: seq[RequestSpec]) =
  createDir(outDir)
  var includes: seq[string]

  for ev in events:
    var fields, decode = ""
    for i in 0 ..< ev.fieldNames.len:
      fields.add("    " & nimToCpp(ev.fieldTypes[i]) & " " & ev.fieldNames[i] & "{};\n")
      decode.add("            if (key == \"" & ev.fieldNames[i] & "\") { " &
                  cppDecodeExpr(ev.fieldNames[i], ev.fieldTypes[i]) & " }\n")
      if i < ev.fieldNames.len - 1:
        decode.add("            else ")
      else:
        decode.add("            else { nim_cbor::skip(dec); }\n")

    let header = "// AUTO-GENERATED\n#pragma once\n" &
      "#include \"nim_cbor.hpp\"\n#include \"types.hpp\"\n\n" &
      "namespace nim_broker {\n\n" &
      "struct " & ev.name & "Data {\n" & fields & "\n" &
      "    static " & ev.name & "Data decodeFrom(uint8_t const* buf, size_t len) {\n" &
      "        " & ev.name & "Data result{};\n" &
      "        nim_cbor::Decoder dec{buf, len};\n" &
      "        int nf = nim_cbor::decodeMapLen(dec);\n" &
      "        for (int i = 0; i < nf; ++i) {\n" &
      "            auto key = nim_cbor::decodeText(dec);\n" &
      decode &
      "        }\n        return result;\n    }\n};\n\n" &
      "} // namespace nim_broker\n"

    let fname = ev.name & "_event.hpp"
    writeFile(outDir / fname, header)
    includes.add(fname)

  # Write umbrella header
  var h = "// AUTO-GENERATED\n#pragma once\n#include \"../include/nim_broker/ffi.h\"\n"
  for inc in includes:
    h.add("#include \"" & inc & "\"\n")
  writeFile(outDir / "ffi_bindings.h", h)
  writeFile(outDir / "ffi_bindings.cpp", "// AUTO-GENERATED\n#include \"ffi_bindings.h\"\n")
