/**
 * api_request_broker.hpp — C++ RequestBroker base template.
 *
 * All operator() overloads block the calling thread until Nim processes.
 *
 * ResultT must satisfy NimCborDecodable:
 *   static ResultT ResultT::decodeFrom(uint8_t const* buf, size_t len);
 *
 * Derived classes implement typed operator() overloads that encode
 * arguments into CBOR and delegate to callNim().
 *
 * Example:
 *   class PingRequest : public ApiRequestBrokerBase<PongResult> {
 *   public:
 *     using Base = ApiRequestBrokerBase<PongResult>;
 *     using Base::Base;
 *
 *     tl::expected<Result, std::string> operator()() {
 *       std::vector<uint8_t> buf;
 *       nim_cbor::encodeMapLen(buf, 0);
 *       return callNim("Ping#0", buf);
 *     }
 *
 *     tl::expected<Result, std::string> operator()(int32_t seq) {
 *       std::vector<uint8_t> buf;
 *       nim_cbor::encodeMapLen(buf, 1);
 *       nim_cbor::encodeText(buf, "seq");
 *       nim_cbor::encodeInt(buf, seq);
 *       return callNim("Ping#1", buf);
 *     }
 *   };
 */
#pragma once
#include <cstdint>
#include <string>
#include <vector>
#include "tl/expected.hpp"
#include "types.hpp"
#include "ffi.h"

namespace nim_broker {

template <NimCborDecodable ResultT>
class ApiRequestBrokerBase {
public:
    using Result = ResultT;

    explicit ApiRequestBrokerBase(uint64_t ctxId) noexcept
        : ctxId_(ctxId) {}

    virtual ~ApiRequestBrokerBase() = default;

    ApiRequestBrokerBase(ApiRequestBrokerBase const&)            = delete;
    ApiRequestBrokerBase& operator=(ApiRequestBrokerBase const&) = delete;
    ApiRequestBrokerBase(ApiRequestBrokerBase&&)                 = default;
    ApiRequestBrokerBase& operator=(ApiRequestBrokerBase&&)      = default;

    [[nodiscard]] uint64_t contextId() const noexcept { return ctxId_; }

protected:
    [[nodiscard]] tl::expected<Result, std::string>
    callNim(char const* tag, std::vector<uint8_t> const& buf) const {
        char     respName[128]{};
        uint8_t* respPtr = nullptr;
        int      respLen = 0;
        char*    errMsg  = nullptr;
        int      errLen  = 0;

        int rc = ::nimbroker_request(
            ctxId_, tag,
            buf.empty() ? nullptr : const_cast<uint8_t*>(buf.data()),
            static_cast<int>(buf.size()),
            respName, &respPtr, &respLen,
            &errMsg, &errLen);

        if (rc != NIMBROKER_OK) {
            std::string err = errMsg
                ? std::string(errMsg, size_t(errLen > 0 ? errLen : 0))
                : "nimbroker_request failed";
            if (errMsg) ::nimbroker_free(errMsg);
            return tl::unexpected(std::move(err));
        }

        NimBuffer guard{respPtr, static_cast<size_t>(respLen)};
        if (guard.empty()) return Result{};
        return Result::decodeFrom(guard.data(), guard.size());
    }

private:
    uint64_t ctxId_;
};

} // namespace nim_broker
