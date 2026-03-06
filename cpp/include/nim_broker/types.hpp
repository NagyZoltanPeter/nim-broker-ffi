/**
 * types.hpp — C++ mirror types and helpers for nim-broker-ffi.
 *
 *   NimBuffer      RAII move-only wrapper for Nim-allocated buffers
 *   nim_cbor::*    Header-only CBOR codec matching Nim's cbor.nim
 *   Concepts       NimCborDecodable<T> for static dispatch
 */
#pragma once
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <span>
#include <string>
#include <string_view>
#include <type_traits>
#include <vector>
#include "tl/expected.hpp"
#include "ffi.h"

namespace nim_broker {

// ─── NimBuffer ──────────────────────────────────────────────────────────

class NimBuffer {
public:
    NimBuffer() noexcept = default;
    NimBuffer(uint8_t* p, size_t n) noexcept : ptr_(p), len_(n) {}
    ~NimBuffer() noexcept { release(); }

    NimBuffer(NimBuffer const&)            = delete;
    NimBuffer& operator=(NimBuffer const&) = delete;

    NimBuffer(NimBuffer&& o) noexcept
        : ptr_(o.ptr_), len_(o.len_) { o.ptr_ = nullptr; o.len_ = 0; }

    NimBuffer& operator=(NimBuffer&& o) noexcept {
        if (this != &o) {
            release();
            ptr_ = o.ptr_; len_ = o.len_;
            o.ptr_ = nullptr; o.len_ = 0;
        }
        return *this;
    }

    [[nodiscard]] uint8_t*       data()       noexcept { return ptr_; }
    [[nodiscard]] uint8_t const* data() const noexcept { return ptr_; }
    [[nodiscard]] size_t         size() const noexcept { return len_; }
    [[nodiscard]] bool           empty()const noexcept { return len_ == 0; }

    [[nodiscard]] std::span<uint8_t const> span() const noexcept {
        return {ptr_, len_};
    }

    void release() noexcept {
        if (ptr_) { ::nimbroker_free(ptr_); ptr_ = nullptr; len_ = 0; }
    }

private:
    uint8_t* ptr_{nullptr};
    size_t   len_{0};
};

// ─── nim_cbor — header-only CBOR codec ──────────────────────────────────

namespace nim_cbor {

// Encoder ────────────────────────────────────────────────────────────────

inline void writeHead(std::vector<uint8_t>& buf, uint8_t major, uint64_t v) {
    if (v <= 23) {
        buf.push_back(major | uint8_t(v));
    } else if (v <= 0xFF) {
        buf.push_back(major | 24);
        buf.push_back(uint8_t(v));
    } else if (v <= 0xFFFF) {
        buf.push_back(major | 25);
        buf.push_back(uint8_t(v >> 8));
        buf.push_back(uint8_t(v));
    } else if (v <= 0xFFFF'FFFF) {
        buf.push_back(major | 26);
        for (int s = 24; s >= 0; s -= 8)
            buf.push_back(uint8_t(v >> s));
    } else {
        buf.push_back(major | 27);
        for (int s = 56; s >= 0; s -= 8)
            buf.push_back(uint8_t(v >> s));
    }
}

inline void encodeUInt   (std::vector<uint8_t>& b, uint64_t v)     { writeHead(b, 0x00, v); }
inline void encodeInt    (std::vector<uint8_t>& b, int64_t v)      { v >= 0 ? writeHead(b, 0x00, uint64_t(v)) : writeHead(b, 0x20, uint64_t(-1 - v)); }
inline void encodeBool   (std::vector<uint8_t>& b, bool v)         { b.push_back(v ? 0xF5 : 0xF4); }
inline void encodeNull   (std::vector<uint8_t>& b)                 { b.push_back(0xF6); }

inline void encodeFloat32(std::vector<uint8_t>& b, float v) {
    b.push_back(0xFA);
    uint32_t bits; std::memcpy(&bits, &v, 4);
    for (int s = 24; s >= 0; s -= 8) b.push_back(uint8_t(bits >> s));
}

inline void encodeFloat64(std::vector<uint8_t>& b, double v) {
    b.push_back(0xFB);
    uint64_t bits; std::memcpy(&bits, &v, 8);
    for (int s = 56; s >= 0; s -= 8) b.push_back(uint8_t(bits >> s));
}

inline void encodeText(std::vector<uint8_t>& b, std::string_view s) {
    writeHead(b, 0x60, s.size());
    for (char c : s) b.push_back(uint8_t(c));
}

inline void encodeBytes(std::vector<uint8_t>& b, std::span<uint8_t const> d) {
    writeHead(b, 0x40, d.size());
    for (uint8_t x : d) b.push_back(x);
}

inline void encodeMapLen  (std::vector<uint8_t>& b, size_t n) { writeHead(b, 0xA0, n); }
inline void encodeArrayLen(std::vector<uint8_t>& b, size_t n) { writeHead(b, 0x80, n); }

// Decoder ────────────────────────────────────────────────────────────────

struct Decoder {
    uint8_t const* data;
    size_t         len;
    size_t         pos{0};

    [[nodiscard]] bool ok()      const noexcept { return pos <= len; }
    [[nodiscard]] bool atEnd()   const noexcept { return pos >= len; }
    [[nodiscard]] bool canRead(size_t n) const noexcept { return pos + n <= len; }

    uint8_t readByte()  { assert(canRead(1)); return data[pos++]; }

    uint16_t readU16() {
        assert(canRead(2));
        uint16_t v = (uint16_t(data[pos]) << 8) | data[pos+1];
        pos += 2; return v;
    }

    uint32_t readU32() {
        assert(canRead(4));
        uint32_t v = 0;
        for (int i = 0; i < 4; ++i) v = (v << 8) | data[pos + i];
        pos += 4; return v;
    }

    uint64_t readU64() {
        assert(canRead(8));
        uint64_t v = 0;
        for (int i = 0; i < 8; ++i) v = (v << 8) | data[pos + i];
        pos += 8; return v;
    }

    uint64_t decodeArg(uint8_t add) {
        if (add <= 23) return add;
        if (add == 24) return readByte();
        if (add == 25) return readU16();
        if (add == 26) return readU32();
        if (add == 27) return readU64();
        return 0;
    }
};

inline uint64_t decodeUInt(Decoder& d) {
    uint8_t b = d.readByte();
    return d.decodeArg(b & 0x1F);
}

inline int64_t decodeInt(Decoder& d) {
    uint8_t b = d.readByte();
    uint8_t major = b & 0xE0, add = b & 0x1F;
    uint64_t v = d.decodeArg(add);
    return (major == 0x00) ? int64_t(v) : (-1LL - int64_t(v));
}

inline double decodeFloat(Decoder& d) {
    uint8_t b = d.readByte();
    if (b == 0xFA) {
        uint32_t bits = d.readU32();
        float f; std::memcpy(&f, &bits, 4); return double(f);
    }
    // 0xFB
    uint64_t bits = d.readU64();
    double f; std::memcpy(&f, &bits, 8); return f;
}

inline bool decodeBool(Decoder& d) { return d.readByte() == 0xF5; }

inline std::string decodeText(Decoder& d) {
    uint8_t b = d.readByte();
    size_t n = size_t(d.decodeArg(b & 0x1F));
    assert(d.canRead(n));
    std::string s(reinterpret_cast<char const*>(d.data + d.pos), n);
    d.pos += n; return s;
}

inline std::vector<uint8_t> decodeBytes(Decoder& d) {
    uint8_t b = d.readByte();
    size_t n = size_t(d.decodeArg(b & 0x1F));
    assert(d.canRead(n));
    std::vector<uint8_t> v(d.data + d.pos, d.data + d.pos + n);
    d.pos += n; return v;
}

inline int decodeMapLen(Decoder& d)   { uint8_t b = d.readByte(); return int(d.decodeArg(b & 0x1F)); }
inline int decodeArrayLen(Decoder& d) { uint8_t b = d.readByte(); return int(d.decodeArg(b & 0x1F)); }

inline void skip(Decoder& d) {
    uint8_t b = d.readByte();
    uint8_t major = b & 0xE0, add = b & 0x1F;
    switch (major) {
    case 0x00: case 0x20: d.decodeArg(add); break;
    case 0x40: case 0x60: { size_t n = d.decodeArg(add); d.pos += n; break; }
    case 0x80: { int n = int(d.decodeArg(add)); for (int i=0; i<n; ++i) skip(d); break; }
    case 0xA0: { int n = int(d.decodeArg(add)); for (int i=0; i<n; ++i) { skip(d); skip(d); } break; }
    case 0xE0:
        switch (b) {
        case 0xF9: d.pos += 2; break;
        case 0xFA: d.pos += 4; break;
        case 0xFB: d.pos += 8; break;
        default: break;
        }
        break;
    }
}

} // namespace nim_cbor

// ─── Concept: T must provide static decodeFrom(buf, len) ────────────────

template <typename T>
concept NimCborDecodable = requires(uint8_t const* p, size_t n) {
    { T::decodeFrom(p, n) } -> std::same_as<T>;
};

} // namespace nim_broker
