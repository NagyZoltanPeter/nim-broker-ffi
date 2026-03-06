{.push raises: [], gcsafe.}

## Global registry of active ModuleContext instances.
##
## Fixed-size array of MaxModules slots, protected by a Lock.
## IDs start at 1 (0 = invalid/no module).

import std/[locks, atomics]
import results
import ../serialization/envelope

export results

const MaxModules* = 8

type
  RegistrySlot = object
    used:   bool
    id:     uint64
    ctx:    pointer   ## erased ptr ModuleContext to avoid circular deps

var
  gSlots:       array[MaxModules, RegistrySlot]
  gLock:        Lock
  gNextId:      Atomic[uint64]
  gInitialized: Atomic[bool]

proc initRegistry*() =
  var expected = false
  if gInitialized.compareExchange(expected, true):
    initLock(gLock)
    gNextId.store(1'u64)

proc allocSlot*(ctx: pointer): Result[uint64, string] =
  initRegistry()
  withLock(gLock):
    for i in 0 ..< MaxModules:
      if not gSlots[i].used:
        let id = gNextId.fetchAdd(1'u64)
        gSlots[i] = RegistrySlot(used: true, id: id, ctx: ctx)
        return ok(id)
  err("module registry full (max " & $MaxModules & ")")

proc freeSlot*(id: uint64) =
  withLock(gLock):
    for i in 0 ..< MaxModules:
      if gSlots[i].used and gSlots[i].id == id:
        gSlots[i] = RegistrySlot()
        break

proc lookupSlot*(id: uint64): pointer =
  withLock(gLock):
    for i in 0 ..< MaxModules:
      if gSlots[i].used and gSlots[i].id == id:
        return gSlots[i].ctx
  nil

proc usedSlotCount*(): int =
  withLock(gLock):
    for s in gSlots:
      if s.used: inc result

{.pop.}
