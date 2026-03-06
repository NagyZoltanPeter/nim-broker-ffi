{.push raises: [], gcsafe.}

## Buffer lifecycle helpers exported to C++ side.
##
## Contract: Nim allocates -> returns (ptr, len) -> C++ frees via nimbroker_free.

proc nimbroker_alloc*(len: csize_t): pointer {.exportc, cdecl, dynlib.} =
  if len == 0: return nil
  allocShared0(int(len))

proc nimbroker_free*(p: pointer) {.exportc, cdecl, dynlib.} =
  if not p.isNil:
    deallocShared(p)

{.pop.}
