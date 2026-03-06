/**
 * ffi.h — Raw C ABI declarations for nim-broker-ffi.
 *
 * Prefer the typed C++ wrappers in broker.hpp for application code.
 */
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ── Return codes ───────────────────────────────────────────────────── */

#define NIMBROKER_OK   0
#define NIMBROKER_ERR  1

/* ── Library lifecycle ──────────────────────────────────────────────── */

int      nimbroker_init(void);
int      nimbroker_teardown(void);

/* ── Buffer helpers ─────────────────────────────────────────────────── */

void*    nimbroker_alloc(size_t len);
void     nimbroker_free(void* p);

/* ── Module lifecycle ───────────────────────────────────────────────── */

uint64_t nimbroker_module_create(char** errMsg, int* errLen);
int      nimbroker_module_destroy(uint64_t ctxId);

/* ── Request dispatch ───────────────────────────────────────────────── */

int nimbroker_request(
    uint64_t    ctxId,
    char const* brokerName,
    uint8_t*    reqBuf,
    int         reqLen,
    char*       respNameBuf,   /* caller-alloc >= 128 bytes */
    uint8_t**   respBuf,       /* nim-allocated, caller frees */
    int*        respLen,
    char**      errMsg,
    int*        errLen);

/* ── Event emission ─────────────────────────────────────────────────── */

int nimbroker_event_emit(
    uint64_t    ctxId,
    char const* brokerName,
    uint8_t*    data,
    int         dataLen);

/* ── Event callback registration ────────────────────────────────────── */

typedef void (*NimBrokerEventCallback)(
    uint64_t    ctxId,
    char const* eventName,
    uint8_t*    buf,
    size_t      len);

int nimbroker_register_event_callback(NimBrokerEventCallback cb);

#ifdef __cplusplus
}
#endif
