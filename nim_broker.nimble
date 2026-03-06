# Package
version     = "0.1.0"
author      = "Status Research & Development GmbH"
description = "Cross-thread, cross-language (Nim <-> C++) event/request broker with CBOR FFI"
license     = "MIT or Apache-2.0"
srcDir      = "src"
installExt  = @["nim"]

# Dependencies
requires "nim        >= 2.0.0"
requires "chronos    >= 4.0.4"
requires "results    >= 0.5.0"
requires "chronicles >= 0.10.0"
requires "https://github.com/status-im/nim-async-channels.git >= 0.1.0"

# ── Tasks ──────────────────────────────────────────────────────────────────

let nimc     = getEnv("NIMC", "nim")
let nimFlags = getEnv("NIMFLAGS", "")

proc staticLibFlags(mm = "arc"): string =
  "--threads:on --app:staticLib --noMain --mm:" & mm &
  " --nimMainPrefix:nimBroker --tlsEmulation:off" &
  " -d:chronicles_log_level=WARN"

task buildlib, "Compile Nim -> libnim_broker.a (ARC)":
  mkDir("build")
  exec nimc & " c " & staticLibFlags("arc") & " " & nimFlags &
       " --out:build/libnim_broker.a src/nim_broker.nim"

task buildlib_orc, "Compile Nim -> libnim_broker.a (ORC)":
  mkDir("build")
  exec nimc & " c " & staticLibFlags("orc") & " " & nimFlags &
       " --out:build/libnim_broker.a src/nim_broker.nim"

task buildlib_refc, "Compile Nim -> libnim_broker.a (REFC)":
  mkDir("build")
  exec nimc & " c " & staticLibFlags("refc") & " " & nimFlags &
       " --out:build/libnim_broker.a src/nim_broker.nim"

task test, "Run Nim unit tests":
  for f in listFiles(thisDir() & "/tests/nim"):
    if f.endsWith(".nim"):
      exec nimc & " c --mm:arc --threads:on -r " & f
