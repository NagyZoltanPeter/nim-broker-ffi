/**
 * module_context.hpp — ModuleHandle: C++ cover class for a module instance.
 *
 * ModuleHandle manages the Nim module context lifecycle and routes events
 * from the Nim emitter thread to per-module ApiEventBroker instances.
 *
 * Derive from ModuleHandle and override dispatchEvent() to route events
 * to your ApiEventBroker members:
 *
 *   class MyModule : public nim_broker::ModuleHandle {
 *   public:
 *     ApiEventBroker<StatusData> statusEvent;
 *
 *   protected:
 *     void dispatchEvent(uint64_t ctxId, std::string_view name,
 *                        uint8_t const* buf, size_t len) override {
 *       if (name == "Status") statusEvent.dispatch(ctxId, buf, len);
 *     }
 *   };
 */
#pragma once
#include <cstdint>
#include <mutex>
#include <string>
#include <string_view>
#include <unordered_map>
#include "tl/expected.hpp"
#include "types.hpp"
#include "ffi.h"

namespace nim_broker {

class ModuleHandle;

namespace detail {

inline std::mutex& registryMutex() noexcept {
    static std::mutex m;
    return m;
}

inline std::unordered_map<uint64_t, ModuleHandle*>& registry() noexcept {
    static std::unordered_map<uint64_t, ModuleHandle*> r;
    return r;
}

void globalEventDispatch(uint64_t ctxId, char const* eventName,
                         uint8_t* buf, size_t len);

} // namespace detail

class ModuleHandle {
public:
    ModuleHandle() = default;
    virtual ~ModuleHandle() { destroy(); }

    ModuleHandle(ModuleHandle const&)            = delete;
    ModuleHandle& operator=(ModuleHandle const&) = delete;

    ModuleHandle(ModuleHandle&& o) noexcept : ctxId_(o.ctxId_) {
        o.ctxId_ = 0;
        if (ctxId_) reregister();
    }

    ModuleHandle& operator=(ModuleHandle&& o) noexcept {
        if (this != &o) {
            destroy();
            ctxId_ = o.ctxId_; o.ctxId_ = 0;
            if (ctxId_) reregister();
        }
        return *this;
    }

    [[nodiscard]] tl::expected<void, std::string> create() {
        if (ctxId_ != 0)
            return tl::unexpected(std::string("already created"));

        char* errMsg = nullptr;
        int   errLen = 0;
        uint64_t id = ::nimbroker_module_create(&errMsg, &errLen);
        if (id == 0) {
            std::string err = errMsg
                ? std::string(errMsg, size_t(errLen > 0 ? errLen : 0))
                : "nimbroker_module_create failed";
            if (errMsg) ::nimbroker_free(errMsg);
            return tl::unexpected(std::move(err));
        }
        ctxId_ = id;
        registerSelf();
        return {};
    }

    void destroy() noexcept {
        if (ctxId_) {
            unregisterSelf();
            ::nimbroker_module_destroy(ctxId_);
            ctxId_ = 0;
        }
    }

    [[nodiscard]] uint64_t contextId() const noexcept { return ctxId_; }
    [[nodiscard]] bool     valid()     const noexcept { return ctxId_ != 0; }

    virtual void dispatchEvent(uint64_t /*ctxId*/,
                               std::string_view /*eventName*/,
                               uint8_t const* /*buf*/,
                               size_t /*len*/) {}

    static tl::expected<void, std::string> globalInit() {
        int rc = ::nimbroker_register_event_callback(
            reinterpret_cast<NimBrokerEventCallback>(
                &detail::globalEventDispatch));
        if (rc != NIMBROKER_OK)
            return tl::unexpected(
                std::string("event callback registration failed"));
        return {};
    }

private:
    void registerSelf() {
        std::lock_guard lk{detail::registryMutex()};
        detail::registry()[ctxId_] = this;
    }

    void unregisterSelf() {
        std::lock_guard lk{detail::registryMutex()};
        detail::registry().erase(ctxId_);
    }

    void reregister() {
        std::lock_guard lk{detail::registryMutex()};
        detail::registry()[ctxId_] = this;
    }

    uint64_t ctxId_{0};
};

namespace detail {

inline void globalEventDispatch(uint64_t ctxId, char const* eventName,
                                uint8_t* buf, size_t len) {
    ModuleHandle* handle = nullptr;
    {
        std::lock_guard lk{registryMutex()};
        auto it = registry().find(ctxId);
        if (it != registry().end()) handle = it->second;
    }
    if (handle)
        handle->dispatchEvent(ctxId, eventName, buf, len);
    ::nimbroker_free(buf);
}

} // namespace detail

} // namespace nim_broker
