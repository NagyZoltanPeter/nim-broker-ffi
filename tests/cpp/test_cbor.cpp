/**
 * test_cbor.cpp — C++ CBOR codec tests + Nim interop validation.
 */
#include <catch2/catch_test_macros.hpp>
#include <nim_broker/types.hpp>

using namespace nim_broker::nim_cbor;

TEST_CASE("CBOR unsigned int round-trip", "[cbor]") {
    uint64_t vals[] = {0, 1, 23, 24, 255, 256, 65535, 65536,
                       0xFFFF'FFFF, 0xFFFF'FFFF'FFFF'FFFF};
    for (uint64_t v : vals) {
        std::vector<uint8_t> buf;
        encodeUInt(buf, v);
        Decoder dec{buf.data(), buf.size()};
        REQUIRE(decodeUInt(dec) == v);
    }
}

TEST_CASE("CBOR signed int round-trip", "[cbor]") {
    int64_t vals[] = {0, 1, -1, 23, -23, 24, -24,
                      INT32_MAX, INT32_MIN, INT64_MAX};
    for (int64_t v : vals) {
        std::vector<uint8_t> buf;
        encodeInt(buf, v);
        Decoder dec{buf.data(), buf.size()};
        REQUIRE(decodeInt(dec) == v);
    }
}

TEST_CASE("CBOR bool round-trip", "[cbor]") {
    for (bool v : {true, false}) {
        std::vector<uint8_t> buf;
        encodeBool(buf, v);
        Decoder dec{buf.data(), buf.size()};
        REQUIRE(decodeBool(dec) == v);
    }
}

TEST_CASE("CBOR text round-trip", "[cbor]") {
    std::string cases[] = {"", "hello", "nim-broker-ffi"};
    for (auto const& s : cases) {
        std::vector<uint8_t> buf;
        encodeText(buf, s);
        Decoder dec{buf.data(), buf.size()};
        REQUIRE(decodeText(dec) == s);
    }
}

TEST_CASE("CBOR bytes round-trip", "[cbor]") {
    std::vector<uint8_t> data{0x00, 0xFF, 0x42, 0xAB};
    std::vector<uint8_t> buf;
    encodeBytes(buf, data);
    Decoder dec{buf.data(), buf.size()};
    REQUIRE(decodeBytes(dec) == data);
}

TEST_CASE("CBOR float64 round-trip", "[cbor]") {
    for (double v : {0.0, 1.0, -1.0, 3.14159265358979}) {
        std::vector<uint8_t> buf;
        encodeFloat64(buf, v);
        Decoder dec{buf.data(), buf.size()};
        REQUIRE(decodeFloat(dec) == v);
    }
}

TEST_CASE("CBOR map encode/decode", "[cbor]") {
    std::vector<uint8_t> buf;
    encodeMapLen(buf, 2);
    encodeText(buf, "x"); encodeInt(buf, 42);
    encodeText(buf, "y"); encodeText(buf, "world");

    Decoder dec{buf.data(), buf.size()};
    REQUIRE(decodeMapLen(dec) == 2);
    REQUIRE(decodeText(dec) == "x");
    REQUIRE(decodeInt(dec) == 42);
    REQUIRE(decodeText(dec) == "y");
    REQUIRE(decodeText(dec) == "world");
}

TEST_CASE("CBOR skip", "[cbor]") {
    std::vector<uint8_t> buf;
    encodeMapLen(buf, 2);
    encodeText(buf, "skip_me"); encodeInt(buf, 99999);
    encodeText(buf, "keep_me"); encodeText(buf, "value");

    Decoder dec{buf.data(), buf.size()};
    REQUIRE(decodeMapLen(dec) == 2);
    REQUIRE(decodeText(dec) == "skip_me");
    skip(dec);
    REQUIRE(decodeText(dec) == "keep_me");
    REQUIRE(decodeText(dec) == "value");
}

// Nim interop: known byte patterns from Nim's CBOR encoder
TEST_CASE("CBOR interop — uint 42", "[cbor][interop]") {
    std::vector<uint8_t> nim{0x18, 0x2A};  // 42 with 1-byte additional
    Decoder dec{nim.data(), nim.size()};
    REQUIRE(decodeUInt(dec) == 42);
}

TEST_CASE("CBOR interop — text 'hello'", "[cbor][interop]") {
    std::vector<uint8_t> nim{0x65, 'h','e','l','l','o'};
    Decoder dec{nim.data(), nim.size()};
    REQUIRE(decodeText(dec) == "hello");
}

TEST_CASE("CBOR interop — negative int -1", "[cbor][interop]") {
    std::vector<uint8_t> nim{0x20};
    Decoder dec{nim.data(), nim.size()};
    REQUIRE(decodeInt(dec) == -1);
}
