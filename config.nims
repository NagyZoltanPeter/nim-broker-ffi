import std/os

when defined(cpp):
  switch("passC", "-I" & thisDir() / "cpp" / "third_party")
  switch("passC", "-I" & thisDir() / "cpp" / "include")

# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config
