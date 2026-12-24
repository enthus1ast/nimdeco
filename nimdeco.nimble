# Package

version       = "0.1.0"
author        = "enthus1ast"
description   = "Read-only client for TP-Link Deco mesh routers over the TMP protocol (SSH/dropbear on 20001)"
license       = "MIT"
srcDir        = "src"
installExt    = @["nim"]
bin           = @["nimdeco"]


# Dependencies

requires "nim >= 2.4.4"

# nssh lives in the sibling workspace (~/projects/nssh). `nim.cfg` carries the
# same switches for plain `nim c`; nimble does not always inherit them, so the
# package spells them out too.
switch("path", "../nssh/src")
switch("define", "nsshPureRsa")


# Tasks

task test, "Run the offline framing/opcode/fixture tests":
  exec "nim r --hints:off tests/test_framing.nim"

# `nimble build` uses the built-in task (bin = @["nimdeco"] -> src/nimdeco.nim).
