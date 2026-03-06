## Tier-2 standalone C++ stub generator.
## Run with: nimble codegen
##
## Reads broker specs and emits C++ stubs to cpp/generated/.

import std/[os, parseopt]
import ../src/ffi/codegen

const DefaultOutDir = "cpp/generated"

proc main() =
  var outDir = DefaultOutDir
  var p = initOptParser()
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdLongOption:
      if p.key == "outdir": outDir = p.val
    else: discard

  echo "nim-broker-ffi codegen: writing to ", outDir

  # Placeholder — real usage would parse broker definitions.
  let events:   seq[EventSpec]   = @[]
  let requests: seq[RequestSpec] = @[]
  writeGeneratedFiles(outDir, events, requests)
  echo "Done."

main()
