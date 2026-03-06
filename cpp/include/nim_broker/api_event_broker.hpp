/**
 * api_event_broker.hpp — C++ EventBroker wrapper template.
 *
 * DataT must satisfy NimCborDecodable:
 *   static DataT DataT::decodeFrom(uint8_t const* buf, size_t len);
 *
 * Usage:
 *   using MyEventBroker = nim_broker::ApiEventBroker<MyEventData>;
 *   auto handle = broker.listen([](auto const& d) { ... });
 *   broker.dropListener(handle);
 *
 * Listeners run in the Nim emitter thread — callbacks must be thread-safe.
 */
#pragma once
#include <cstdint>
#include <functional>
#include <unordered_map>
#include "types.hpp"

namespace nim_broker {

template <NimCborDecodable DataT>
class ApiEventBroker {
public:
    using Data     = DataT;
    using Callback = std::function<void(Data const&)>;

    ApiEventBroker()  = default;
    ~ApiEventBroker() = default;

    ApiEventBroker(ApiEventBroker const&)            = delete;
    ApiEventBroker& operator=(ApiEventBroker const&) = delete;
    ApiEventBroker(ApiEventBroker&&)                 = default;
    ApiEventBroker& operator=(ApiEventBroker&&)      = default;

    [[nodiscard]] uint64_t listen(Callback cb) {
        auto id = ++nextId_;
        listeners_.emplace(id, std::move(cb));
        return id;
    }

    void dropListener(uint64_t handle) {
        listeners_.erase(handle);
    }

    void dropAll() {
        listeners_.clear();
    }

    void dispatch(uint64_t /*ctxId*/, uint8_t const* buf, size_t len) {
        Data d = Data::decodeFrom(buf, len);
        for (auto& [id, cb] : listeners_)
            if (cb) cb(d);
    }

private:
    std::unordered_map<uint64_t, Callback> listeners_;
    uint64_t nextId_{0};
};

} // namespace nim_broker
