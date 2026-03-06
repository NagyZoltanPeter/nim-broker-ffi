import std/unittest
import ../../src/serialization/cbor

suite "CBOR round-trip":

  test "unsigned integers":
    for v in [0'u64, 1, 23, 24, 255, 256, 65535, 65536,
              uint64(high(int32)), uint64(high(int64))]:
      var buf: seq[byte]
      cborEncodeUInt(buf, v)
      var dec = initCborDecoder(buf)
      let got = cborDecodeUInt(dec)
      check got.isOk()
      check got.value == v

  test "signed integers":
    for v in [0'i64, 1, -1, 23, -23, 24, -24,
              int64(high(int32)), int64(low(int32)), int64(high(int64))]:
      var buf: seq[byte]
      cborEncodeInt(buf, v)
      var dec = initCborDecoder(buf)
      let got = cborDecodeInt(dec)
      check got.isOk()
      check got.value == v

  test "booleans":
    for v in [true, false]:
      var buf: seq[byte]
      cborEncodeBool(buf, v)
      var dec = initCborDecoder(buf)
      check cborDecodeBool(dec).value == v

  test "text strings":
    for s in ["", "hello", "nim-broker-ffi", "utf8: 日本語"]:
      var buf: seq[byte]
      cborEncodeText(buf, s)
      var dec = initCborDecoder(buf)
      check cborDecodeText(dec).value == s

  test "byte strings":
    let data = @[0x00'u8, 0xFF, 0x42, 0xAB]
    var buf: seq[byte]
    cborEncodeBytes(buf, data)
    var dec = initCborDecoder(buf)
    check cborDecodeBytes(dec).value == data

  test "float64":
    for v in [0.0, 1.0, -1.0, 3.14159, 1.0e100]:
      var buf: seq[byte]
      cborEncodeFloat64(buf, v)
      var dec = initCborDecoder(buf)
      check cborDecodeFloat64(dec).value == v

  test "float32":
    let v = 3.14'f32
    var buf: seq[byte]
    cborEncodeFloat32(buf, v)
    var dec = initCborDecoder(buf)
    check cborDecodeFloat32(dec).value == v

  test "map encoding":
    var buf: seq[byte]
    cborEncodeMapLen(buf, 2)
    cborEncodeText(buf, "x"); cborEncodeInt(buf, 42)
    cborEncodeText(buf, "y"); cborEncodeText(buf, "hello")

    var dec = initCborDecoder(buf)
    check cborDecodeMapLen(dec).value == 2
    check cborDecodeText(dec).value == "x"
    check cborDecodeInt(dec).value == 42
    check cborDecodeText(dec).value == "y"
    check cborDecodeText(dec).value == "hello"

  test "skip":
    var buf: seq[byte]
    cborEncodeMapLen(buf, 1)
    cborEncodeText(buf, "unknown"); cborEncodeInt(buf, 999)

    var dec = initCborDecoder(buf)
    discard cborDecodeMapLen(dec)
    check cborDecodeText(dec).value == "unknown"
    check cborDecodeSkip(dec).isOk()

  test "ptr+len decoder":
    var s: seq[byte]
    cborEncodeText(s, "ffi test")
    var dec = initCborDecoder(cast[ptr UncheckedArray[byte]](addr s[0]), s.len)
    check cborDecodeText(dec).value == "ffi test"
