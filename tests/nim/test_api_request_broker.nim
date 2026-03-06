import std/unittest
import ../../src/broker/api_request_broker
import ../../src/broker/types

type GreetingResult* = object
  message*: string
  code*:    int32

ApiRequestBroker Greet -> GreetingResult:
  sig0()
  sig1(lang: string)
  sig2(lang: string, formal: bool)

suite "ApiRequestBroker — types":

  test "Sig0Data empty":
    let s = Greet_Sig0Data()
    check s is Greet_Sig0Data

  test "Sig1Data fields":
    let s = Greet_Sig1Data(lang: "en")
    check s.lang == "en"

  test "Sig2Data fields":
    let s = Greet_Sig2Data(lang: "de", formal: true)
    check s.lang == "de"
    check s.formal

  test "SigVariant":
    let v0 = GreetSigVariant(kind: skGreet0, sig0: Greet_Sig0Data())
    let v1 = GreetSigVariant(kind: skGreet1, sig1: Greet_Sig1Data(lang: "fr"))
    let v2 = GreetSigVariant(kind: skGreet2,
                              sig2: Greet_Sig2Data(lang: "ja", formal: true))
    check v0.kind == skGreet0
    check v1.sig1.lang == "fr"
    check v2.sig2.formal

suite "ApiRequestBroker — CBOR":

  test "Sig0 round-trip":
    let enc = encodeGreetSig0(Greet_Sig0Data())
    check enc.len > 0
    check decodeGreetSig0(enc).isOk()

  test "Sig1 round-trip":
    let enc = encodeGreetSig1(Greet_Sig1Data(lang: "es"))
    let dec = decodeGreetSig1(enc)
    check dec.isOk()
    check dec.value.lang == "es"

  test "Sig2 round-trip":
    let enc = encodeGreetSig2(Greet_Sig2Data(lang: "zh", formal: false))
    let dec = decodeGreetSig2(enc)
    check dec.isOk()
    check dec.value.lang == "zh"
    check not dec.value.formal

suite "ApiRequestBroker — provider":

  test "setProvider / dropProvider":
    let r = setProviderGreet(
      proc(ctxId: uint64; sig: GreetSigVariant): Result[GreetingResult, string] {.gcsafe.} =
        ok(GreetingResult(message: "hi", code: 0)))
    check r.isOk()
    dropProviderGreet()

  test "double set returns error":
    let r1 = setProviderGreet(
      proc(ctxId: uint64; sig: GreetSigVariant): Result[GreetingResult, string] {.gcsafe.} =
        ok(GreetingResult()))
    check r1.isOk()
    let r2 = setProviderGreet(
      proc(ctxId: uint64; sig: GreetSigVariant): Result[GreetingResult, string] {.gcsafe.} =
        ok(GreetingResult()))
    check r2.isErr()
    dropProviderGreet()

  test "dispatch without provider fails":
    check dispatchGreet(0'u64, 0, @[]).isErr()

  test "dispatch with provider":
    discard setProviderGreet(
      proc(ctxId: uint64; sig: GreetSigVariant): Result[GreetingResult, string] {.gcsafe.} =
        case sig.kind
        of skGreet0: ok(GreetingResult(message: "hi", code: 0))
        of skGreet1: ok(GreetingResult(message: "hello " & sig.sig1.lang, code: 1))
        of skGreet2: ok(GreetingResult(message: "buenos dias", code: 2)))

    let enc0 = encodeGreetSig0(Greet_Sig0Data())
    check dispatchGreet(0'u64, 0, enc0).isOk()

    let enc1 = encodeGreetSig1(Greet_Sig1Data(lang: "jp"))
    check dispatchGreet(0'u64, 1, enc1).isOk()
    dropProviderGreet()

# Fire-and-forget broker (no result type)

ApiRequestBroker LogMessage:
  sig0()
  sig1(msg: string)

suite "ApiRequestBroker — fire-and-forget":

  test "dispatch with no-result provider":
    var logged = ""
    discard setProviderLogMessage(
      proc(ctxId: uint64; sig: LogMessageSigVariant) {.gcsafe.} =
        {.cast(gcsafe).}:
          case sig.kind
          of skLogMessage0: discard
          of skLogMessage1: logged = sig.sig1.msg)

    let enc = encodeLogMessageSig1(LogMessage_Sig1Data(msg: "test log"))
    check dispatchLogMessage(0'u64, 1, enc).isOk()
    check logged == "test log"
    dropProviderLogMessage()
