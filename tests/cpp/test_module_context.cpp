/**
 * test_module_context.cpp — C++ integration tests for ModuleHandle,
 * request dispatch, event routing, and RAII types.
 *
 * Requires the Nim static library linked in.
 */
#include <atomic>
#include <cstring>
#include <string>
#include <vector>
#include <catch2/catch_test_macros.hpp>
#include <nim_broker/broker.hpp>

// ── Data types ──────────────────────────────────────────────────────────

struct PingData {
    int32_t     seq{};
    std::string payload{};

    static PingData decodeFrom(uint8_t const* buf, size_t len) {
        PingData r{};
        if (!buf || len == 0) return r;
        nim_broker::nim_cbor::Decoder dec{buf, len};
        int nf = nim_broker::nim_cbor::decodeMapLen(dec);
        for (int i = 0; i < nf; ++i) {
            auto key = nim_broker::nim_cbor::decodeText(dec);
            if      (key == "seq")     r.seq     = int32_t(nim_broker::nim_cbor::decodeInt(dec));
            else if (key == "payload") r.payload = nim_broker::nim_cbor::decodeText(dec);
            else                       nim_broker::nim_cbor::skip(dec);
        }
        return r;
    }
};

struct StatusEvent {
    std::string state{};

    static StatusEvent decodeFrom(uint8_t const* buf, size_t len) {
        StatusEvent r{};
        if (!buf || len == 0) return r;
        nim_broker::nim_cbor::Decoder dec{buf, len};
        int nf = nim_broker::nim_cbor::decodeMapLen(dec);
        for (int i = 0; i < nf; ++i) {
            auto key = nim_broker::nim_cbor::decodeText(dec);
            if (key == "state") r.state = nim_broker::nim_cbor::decodeText(dec);
            else                nim_broker::nim_cbor::skip(dec);
        }
        return r;
    }
};

// ── Module fixture ──────────────────────────────────────────────────────

struct TestModule : nim_broker::ModuleHandle {
    nim_broker::ApiEventBroker<StatusEvent> statusEvent;

    void dispatchEvent(uint64_t ctxId, std::string_view name,
                       uint8_t const* buf, size_t len) override {
        if (name == "StatusEvent") statusEvent.dispatch(ctxId, buf, len);
    }
};

// ── Tests ───────────────────────────────────────────────────────────────

TEST_CASE("Library init/teardown", "[lifecycle]") {
    REQUIRE(nimbroker_init() == NIMBROKER_OK);
    REQUIRE(nimbroker_init() == NIMBROKER_OK);  // idempotent
    REQUIRE(nimbroker_teardown() == NIMBROKER_OK);
}

TEST_CASE("ModuleHandle create/destroy", "[lifecycle]") {
    REQUIRE(nimbroker_init() == NIMBROKER_OK);
    auto r = nim_broker::ModuleHandle::globalInit();
    REQUIRE(r.has_value());

    TestModule mod;
    auto cr = mod.create();
    REQUIRE(cr.has_value());
    REQUIRE(mod.valid());
    REQUIRE(mod.contextId() != 0);

    mod.destroy();
    REQUIRE(!mod.valid());
}

TEST_CASE("Module cap enforcement (max 8)", "[lifecycle]") {
    REQUIRE(nimbroker_init() == NIMBROKER_OK);

    std::vector<TestModule> mods(8);
    int created = 0;
    for (auto& m : mods) {
        auto r = m.create();
        if (r.has_value()) ++created;
    }
    REQUIRE(created <= 8);

    if (created == 8) {
        TestModule extra;
        auto r = extra.create();
        REQUIRE(!r.has_value());
    }

    for (auto& m : mods) m.destroy();
}

TEST_CASE("NimBuffer RAII", "[types]") {
    REQUIRE(nimbroker_init() == NIMBROKER_OK);
    {
        auto* p = static_cast<uint8_t*>(nimbroker_alloc(32));
        REQUIRE(p != nullptr);
        std::memset(p, 0xAB, 32);
        nim_broker::NimBuffer buf{p, 32};
        REQUIRE(!buf.empty());
        REQUIRE(buf.size() == 32);
        REQUIRE(buf.data()[0] == 0xAB);
    }
}

TEST_CASE("tl::expected basic", "[types]") {
    auto ok  = tl::expected<int, std::string>{42};
    auto err = tl::expected<int, std::string>{tl::unexpected("oops")};
    REQUIRE(ok.has_value());
    REQUIRE(*ok == 42);
    REQUIRE(!err.has_value());
    REQUIRE(err.error() == "oops");
}

TEST_CASE("tl::expected<void, E>", "[types]") {
    tl::expected<void, std::string> ok{};
    REQUIRE(ok.has_value());
    tl::expected<void, std::string> err{tl::unexpected(std::string("fail"))};
    REQUIRE(!err.has_value());
}

TEST_CASE("Buffer interop: alloc/free", "[buffer]") {
    REQUIRE(nimbroker_init() == NIMBROKER_OK);
    auto* p = static_cast<uint8_t*>(nimbroker_alloc(16));
    REQUIRE(p != nullptr);
    nimbroker_free(p);
}
