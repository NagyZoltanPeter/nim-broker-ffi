import std/unittest
import ../../src/broker/api_event_broker
import ../../src/broker/types

ApiEventBroker MyTestEvent:
  value: int32
  label: string

suite "ApiEventBroker":

  test "encode / decode round-trip":
    let d = MyTestEventData(value: 42, label: "hello")
    let encoded = encodeMyTestEvent(d)
    check encoded.len > 0
    let decoded = decodeMyTestEvent(encoded)
    check decoded.isOk()
    check decoded.value.value == 42
    check decoded.value.label == "hello"

  test "unknown fields are skipped":
    var extra: seq[byte]
    extra.cborEncodeMapLen(3)
    extra.cborEncodeText("value"); extra.cborEncodeInt(7)
    extra.cborEncodeText("extra"); extra.cborEncodeText("ignored")
    extra.cborEncodeText("label"); extra.cborEncodeText("world")
    let decoded = decodeMyTestEvent(extra)
    check decoded.isOk()
    check decoded.value.value == 7
    check decoded.value.label == "world"

  test "listen / dropListener":
    var called = 0
    let h = listenMyTestEvent(1'u64,
      proc(ctxId: uint64; d: MyTestEventData) {.gcsafe.} = inc called)
    check h.isOk()
    dropMyTestEventListener(1'u64, h.value)
    check called == 0

  test "nil callback returns error":
    check listenMyTestEvent(1'u64, nil).isErr()

ApiEventBroker NetworkPacket:
  srcAddr: string
  dstAddr: string
  payload: seq[byte]
  ttl:     uint8

suite "ApiEventBroker multi-field":

  test "NetworkPacket round-trip":
    let pkt = NetworkPacketData(
      srcAddr: "10.0.0.1", dstAddr: "10.0.0.2",
      payload: @[1'u8, 2, 3], ttl: 64)
    let enc = encodeNetworkPacket(pkt)
    let dec = decodeNetworkPacket(enc)
    check dec.isOk()
    check dec.value.srcAddr == "10.0.0.1"
    check dec.value.ttl == 64
    check dec.value.payload == @[1'u8, 2, 3]
