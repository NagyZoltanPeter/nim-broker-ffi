{.push raises: [], gcsafe.}

## Minimal CBOR (RFC 7049) codec.
##
## Supports: unsigned/negative integers, byte/text strings, arrays,
## maps, booleans, null, float32/float64.
## All allocations land on the GC heap (seq[byte]); cross-thread
## transfer copies into allocShared buffers elsewhere.

import std/[endians, strutils]
import results

export results

# ── Major types ──────────────────────────────────────────────────────────

const
  MtUInt*   = 0x00'u8
  MtNInt*   = 0x20'u8
  MtBytes*  = 0x40'u8
  MtText*   = 0x60'u8
  MtArray*  = 0x80'u8
  MtMap*    = 0xA0'u8
  MtSimple* = 0xE0'u8

  CborFalse*   = 0xF4'u8
  CborTrue*    = 0xF5'u8
  CborNull*    = 0xF6'u8
  CborFloat32* = 0xFA'u8
  CborFloat64* = 0xFB'u8

# ── Encoder ──────────────────────────────────────────────────────────────

proc writeHead(buf: var seq[byte]; major: uint8; val: uint64) =
  if val <= 23:
    buf.add(major or uint8(val))
  elif val <= 0xFF'u64:
    buf.add(major or 24'u8); buf.add(uint8(val))
  elif val <= 0xFFFF'u64:
    buf.add(major or 25'u8)
    var b: array[2, byte]; bigEndian16(addr b, unsafeAddr val)
    buf.add(b)
  elif val <= 0xFFFF_FFFF'u64:
    buf.add(major or 26'u8)
    var b: array[4, byte]; bigEndian32(addr b, unsafeAddr val)
    buf.add(b)
  else:
    buf.add(major or 27'u8)
    var b: array[8, byte]; bigEndian64(addr b, unsafeAddr val)
    buf.add(b)

proc cborEncodeUInt*(buf: var seq[byte]; v: uint64) =
  writeHead(buf, MtUInt, v)

proc cborEncodeInt*(buf: var seq[byte]; v: int64) =
  if v >= 0: writeHead(buf, MtUInt, uint64(v))
  else:      writeHead(buf, MtNInt, uint64(-1 - v))

proc cborEncodeBool*(buf: var seq[byte]; v: bool) =
  buf.add(if v: CborTrue else: CborFalse)

proc cborEncodeNull*(buf: var seq[byte]) =
  buf.add(CborNull)

proc cborEncodeFloat32*(buf: var seq[byte]; v: float32) =
  buf.add(CborFloat32)
  var b: array[4, byte]; bigEndian32(addr b, unsafeAddr v)
  buf.add(b)

proc cborEncodeFloat64*(buf: var seq[byte]; v: float64) =
  buf.add(CborFloat64)
  var b: array[8, byte]; bigEndian64(addr b, unsafeAddr v)
  buf.add(b)

proc cborEncodeBytes*(buf: var seq[byte]; data: openArray[byte]) =
  writeHead(buf, MtBytes, uint64(data.len))
  for x in data: buf.add(x)

proc cborEncodeText*(buf: var seq[byte]; s: string) =
  writeHead(buf, MtText, uint64(s.len))
  for c in s: buf.add(byte(c))

proc cborEncodeArrayLen*(buf: var seq[byte]; n: int) =
  writeHead(buf, MtArray, uint64(n))

proc cborEncodeMapLen*(buf: var seq[byte]; n: int) =
  writeHead(buf, MtMap, uint64(n))

# ── Decoder ──────────────────────────────────────────────────────────────

type CborDecoder* = object
  data: seq[byte]
  pos:  int

proc initCborDecoder*(data: openArray[byte]): CborDecoder =
  result.data = @data; result.pos = 0

proc initCborDecoder*(buf: ptr UncheckedArray[byte]; len: int): CborDecoder =
  result.data.setLen(len)
  if len > 0: copyMem(addr result.data[0], buf, len)
  result.pos = 0

template checkBounds(d: CborDecoder; n: int) =
  if d.pos + n > d.data.len:
    return err("CBOR: unexpected end of data")

proc readByte(d: var CborDecoder): Result[byte, string] =
  checkBounds(d, 1); let b = d.data[d.pos]; inc d.pos; ok(b)

proc readU16(d: var CborDecoder): Result[uint16, string] =
  checkBounds(d, 2)
  var v: uint16; bigEndian16(addr v, addr d.data[d.pos]); d.pos += 2; ok(v)

proc readU32(d: var CborDecoder): Result[uint32, string] =
  checkBounds(d, 4)
  var v: uint32; bigEndian32(addr v, addr d.data[d.pos]); d.pos += 4; ok(v)

proc readU64(d: var CborDecoder): Result[uint64, string] =
  checkBounds(d, 8)
  var v: uint64; bigEndian64(addr v, addr d.data[d.pos]); d.pos += 8; ok(v)

proc decodeArg(d: var CborDecoder; add: uint8): Result[uint64, string] =
  if   add <= 23: ok(uint64(add))
  elif add == 24: ok(uint64(?readByte(d)))
  elif add == 25: ok(uint64(?readU16(d)))
  elif add == 26: ok(uint64(?readU32(d)))
  elif add == 27: ok(?readU64(d))
  else:           err("CBOR: reserved additional info " & $add)

proc cborDecodeUInt*(d: var CborDecoder): Result[uint64, string] =
  let b = ?readByte(d)
  if (b and 0xE0) != MtUInt:
    return err("CBOR: expected uint, got 0x" & toHex(int(b), 2))
  decodeArg(d, b and 0x1F)

proc cborDecodeInt*(d: var CborDecoder): Result[int64, string] =
  let b = ?readByte(d)
  let major = b and 0xE0; let add = b and 0x1F
  case major
  of MtUInt:
    let v = ?decodeArg(d, add)
    if v > uint64(high(int64)): return err("CBOR: uint overflow for int64")
    ok(int64(v))
  of MtNInt:
    let v = ?decodeArg(d, add)
    ok(-1'i64 - int64(v))
  else:
    err("CBOR: expected int, got 0x" & toHex(int(b), 2))

proc cborDecodeFloat64*(d: var CborDecoder): Result[float64, string] =
  let b = ?readByte(d)
  case b
  of CborFloat32:
    let bits = ?readU32(d)
    var f: float32; copyMem(addr f, unsafeAddr bits, 4)
    ok(float64(f))
  of CborFloat64:
    let bits = ?readU64(d)
    var f: float64; copyMem(addr f, unsafeAddr bits, 8)
    ok(f)
  else:
    err("CBOR: expected float, got 0x" & toHex(int(b), 2))

proc cborDecodeFloat32*(d: var CborDecoder): Result[float32, string] =
  ok(float32(?cborDecodeFloat64(d)))

proc cborDecodeBool*(d: var CborDecoder): Result[bool, string] =
  let b = ?readByte(d)
  case b
  of CborTrue:  ok(true)
  of CborFalse: ok(false)
  else: err("CBOR: expected bool, got 0x" & toHex(int(b), 2))

proc cborDecodeNull*(d: var CborDecoder): Result[void, string] =
  let b = ?readByte(d)
  if b != CborNull: return err("CBOR: expected null")
  ok()

proc cborDecodeText*(d: var CborDecoder): Result[string, string] =
  let b = ?readByte(d)
  if (b and 0xE0) != MtText:
    return err("CBOR: expected text, got 0x" & toHex(int(b), 2))
  let n = int(?decodeArg(d, b and 0x1F))
  checkBounds(d, n)
  var s = newString(n)
  if n > 0: copyMem(addr s[0], addr d.data[d.pos], n)
  d.pos += n
  ok(s)

proc cborDecodeBytes*(d: var CborDecoder): Result[seq[byte], string] =
  let b = ?readByte(d)
  if (b and 0xE0) != MtBytes:
    return err("CBOR: expected bytes, got 0x" & toHex(int(b), 2))
  let n = int(?decodeArg(d, b and 0x1F))
  checkBounds(d, n)
  var v = newSeq[byte](n)
  if n > 0: copyMem(addr v[0], addr d.data[d.pos], n)
  d.pos += n
  ok(v)

proc cborDecodeArrayLen*(d: var CborDecoder): Result[int, string] =
  let b = ?readByte(d)
  if (b and 0xE0) != MtArray:
    return err("CBOR: expected array, got 0x" & toHex(int(b), 2))
  ok(int(?decodeArg(d, b and 0x1F)))

proc cborDecodeMapLen*(d: var CborDecoder): Result[int, string] =
  let b = ?readByte(d)
  if (b and 0xE0) != MtMap:
    return err("CBOR: expected map, got 0x" & toHex(int(b), 2))
  ok(int(?decodeArg(d, b and 0x1F)))

proc cborDecodeSkip*(d: var CborDecoder): Result[void, string] =
  let b = ?readByte(d)
  let major = b and 0xE0; let add = b and 0x1F
  case major
  of MtUInt, MtNInt:
    discard ?decodeArg(d, add)
  of MtBytes, MtText:
    let n = int(?decodeArg(d, add)); checkBounds(d, n); d.pos += n
  of MtArray:
    let n = int(?decodeArg(d, add))
    for _ in 0 ..< n: ?cborDecodeSkip(d)
  of MtMap:
    let n = int(?decodeArg(d, add))
    for _ in 0 ..< n: ?cborDecodeSkip(d); ?cborDecodeSkip(d)
  of MtSimple:
    case b
    of 0xF9'u8: checkBounds(d, 2); d.pos += 2
    of CborFloat32: checkBounds(d, 4); d.pos += 4
    of CborFloat64: checkBounds(d, 8); d.pos += 8
    else: discard
  else:
    return err("CBOR: unsupported major 0x" & toHex(int(major), 2))
  ok()

{.pop.}
