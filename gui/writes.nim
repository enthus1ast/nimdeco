## writes: the write path — and, for now, its refusal.
##
## nimdeco is deliberately read-only (see ../coordination.md, "What I will
## not do: set"): pydeco's WRITE table was not ported and the transport
## refuses `params` for anything outside the read table. This shim keeps the
## GUI honest: it enforces the same guards pydeco's `DecoClient.set` has
## (confirmation required; opcodes never seen in a capture need the extra
## "allow unconfirmed"), and then refuses the send.
##
## The write *metadata* (which writes exist, which are capture-confirmed,
## example params) comes from `decomock_opcodes.nim` — generated from pydeco's
## opcodes.py — until nimdeco exports a data-only WriteSpec table (asked for
## in ../coordination.md). When a real write path ever lands in nimdeco, this
## is the only file that changes.
import std/[json, strutils, tables]
import nimdeco/client
import decomock_opcodes

proc applyWrite*(name: string, params: JsonNode,
                 confirm, allowUnconfirmed: bool): JsonNode =
  ## pydeco's `DecoClient.set` guards, then the policy refusal.
  if name notin WRITE:
    raise newDecoError("unknown write: " & name)
  let w = WRITE[name]
  if not confirm:
    raise newDecoError("write refused: confirmation required " &
      "(tick 'I confirm: this changes the router')")
  if not w.confirmed and not allowUnconfirmed:
    raise newDecoError("write refused: opcode 0x" & toHex(w.code, 4) &
      " (" & name & ") was never seen in a capture; tick 'allow unconfirmed' " &
      "to try it anyway")
  raise newDecoError("writes are not implemented in nimdeco — read-only client")