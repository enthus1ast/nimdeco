# nimdeco — read-only client for TP-Link Deco mesh routers over the TMP
# protocol (SSH/dropbear on TCP/20001 + a direct-tcpip tunnel to the local TMP
# daemon). Nim port of `pydeco`, SSH layer done by `nssh`.
#
#   nimdeco list                      # known read opcodes
#   nimdeco info                      # system info
#   nimdeco devices | clients | reservations | leases
#   nimdeco get <name|opcode>
#   nimdeco snapshot [--category=X]   # read every domain over ONE login
#
# Credentials come from DECO_HOST/DECO_PORT/DECO_EMAIL/DECO_PASSWORD/
# DECO_HOST_KEY_SHA256 or from ~/.config/nimdeco/credentials (see `nimdeco help`).
#
# This CLI performs reads only: every command maps to a GET opcode, and the
# transport refuses any request that carries `params` (a write) unless it is
# built with `-d:nimdecoAllowWrites`.

import std/json
import std/os
import std/parseopt
import std/strutils

import nimdeco/client
import nimdeco/transport
import nimdeco/opcodes

const Usage = """nimdeco — read-only TP-Link Deco (TMP protocol) client

USAGE
  nimdeco list [--category=NAME]     list known read opcodes
  nimdeco show <name>                show one opcode's details
  nimdeco info                       system info (group, mode, components)
  nimdeco devices                    Deco units in the mesh
  nimdeco clients                    associated clients
  nimdeco reservations               DHCP reservations
  nimdeco leases                     active DHCP leases
  nimdeco get <name|opcode>          read one domain by name or 0xNNNN
  nimdeco ping                       liveness probe
  nimdeco snapshot [--category=NAME] [--json] [--out=FILE]
                                     read every domain over ONE login

OPTIONS
  --credentials=FILE                 credential file (default ~/.config/nimdeco/credentials)
  --category=NAME                    restrict to one opcode category
  --json                             dump machine-readable JSON (snapshot/get)
  --out=FILE                         write output to FILE instead of stdout

CREDENTIALS
  environment: DECO_HOST (default 192.168.68.1), DECO_PORT, DECO_EMAIL,
             DECO_PASSWORD, DECO_HOST_KEY_SHA256
  or file:    ~/.config/nimdeco/credentials
              {"host": "192.168.68.1", "email": "you@example.org",
               "password": "...", "host_key_sha256": "<64 hex>"}

  The account email is case-sensitive: the Deco username is
  hex(sha1(email)), so "David@x.org" and "david@x.org" are different users
  and a wrong casing is rejected by the router (which counts failed logins).

SAFETY
  Read-only by design. Writes are compiled out unless nimdeco is built with
  -d:nimdecoAllowWrites, and `get` never sends params.
"""

proc parseOpcode(s: string): int =
  let t = s.strip()
  if t.len > 0 and (t[0] == '0' or t[0] == 'O' or t[0] == 'o'):
    try:
      result = parseHexInt(t)
      return
    except ValueError:
      discard
  result = -1

proc main(): int =
  var pos: seq[string] = @[]
  var cat = ""
  var credFile = ""
  var asJson = false
  var outFile = ""
  var op = initOptParser(commandLineParams())
  for k, key, val in op.getopt():
    case k
    of cmdLongOption, cmdShortOption:
      case key
      of "category":
        cat = val
      of "credentials", "creds":
        credFile = val
      of "json":
        asJson = true
      of "out":
        outFile = val
      of "help", "h":
        echo Usage
        return 0
      else:
        echo "unknown option: --", key
        return 2
    of cmdArgument:
      pos.add(key)
    else:
      discard
  if pos.len == 0:
    echo Usage
    return 0
  let cmd = pos[0]
  if cmd in ["help", "--help", "-h"]:
    echo Usage
    return 0
  if cmd == "list":
    for op in ReadOps:
      if cat.len > 0 and op.category != cat:
        continue
      let live = if op.isLiveConfirmed(): "" else: "  (never seen live)"
      echo op.code.toHex(4).toUpperAscii(), "  ", op.category.alignLeft(10), " ",
        op.name.alignLeft(24), " ", op.description, live
    return 0

  if cmd == "show":
    if pos.len < 2:
      echo "usage: nimdeco show <name>"
      return 2
    let op = findOp(pos[1])
    if op.code < 0:
      stderr.writeLine("unknown read opcode: " & pos[1])
      return 1
    echo op.code.toHex(4).toUpperAscii(), "  ", op.name, "  [", op.category, "]"
    echo "  ", op.description
    echo "  result keys: ", op.resultKeys.join(", ")
    echo "  seen live: ", op.isLiveConfirmed()
    return 0

  var creds: Credentials
  try:
    creds = loadCredentials(credFile)
  except DecoError as e:
    stderr.writeLine("nimdeco: " & e.msg)
    return 2

  let c = newDecoClient(creds)
  try:
    c.connect()
  except DecoError as e:
    stderr.writeLine("nimdeco: connect failed: " & e.msg)
    return 1
  defer:
    c.closeDeco()

  proc emit(text: string) =
    if outFile.len > 0:
      writeFile(outFile, text)
      echo "nimdeco: wrote ", outFile
    else:
      echo text

  try:
    case cmd
    of "snapshot":
      var cats: seq[string] = @[]
      if cat.len > 0:
        cats.add(cat)
      let res = c.snapshot(cats)
      var ok = 0
      var bad = 0
      var lines: seq[string] = @[]
      for op in ReadOps:
        if cat.len > 0 and op.category != cat:
          continue
        if not res.hasKey(op.name):
          continue
        let v = res[op.name]
        if v.kind == JObject and v.hasKey("__error__"):
          bad += 1
          lines.add(op.code.toHex(4).toUpperAscii() & "  " & op.category.alignLeft(10) &
            " " & op.name.alignLeft(24) & "  ERR  " & v["__error__"].getStr())
        else:
          ok += 1
          var keys = ""
          if v.kind == JObject:
            for k, _ in v.pairs:
              if keys.len > 0: keys.add(",")
              keys.add(k)
          else:
            keys = $v.kind
          lines.add(op.code.toHex(4).toUpperAscii() & "  " & op.category.alignLeft(10) &
            " " & op.name.alignLeft(24) & "  OK   " & $(keys.len) & " keys: " &
            keys[0 ..< min(keys.len, 120)])
      if asJson:
        emit(pretty(res))
      else:
        for l in lines:
          echo l
        echo "--- ", ok, " ok, ", bad, " failed"
      return 0
    of "ping":
      echo if c.ping(): "pong" else: "no answer"
    of "info", "devices", "clients", "reservations", "leases":
      let res = case cmd
      of "info": c.getSystemInfo()
      of "devices": c.getDevices()
      of "clients": c.getClients()
      of "reservations": c.getReservations()
      else: c.getDhcpLeases()
      emit(if asJson: $res else: pretty(res))
    of "get":
      if pos.len < 2:
        echo "usage: nimdeco get <name|opcode>"
        return 2
      let code = parseOpcode(pos[1])
      let res = if code >= 0: c.t.call(code) else: c.get(pos[1])
      emit(if asJson: $res else: pretty(res))
    else:
      echo "unknown command: ", cmd
      echo Usage
      return 2
  except DecoError as e:
    stderr.writeLine("nimdeco: " & e.msg)
    return 1
  result = 0

when isMainModule:
  quit(main())