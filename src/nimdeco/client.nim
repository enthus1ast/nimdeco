# Read-only Deco client: a thin, typed facade over the TMP transport.
#
# Port of `pydeco/src/pydeco/client.py`. There are deliberately no write
# helpers here -- only `get`/`getOp` and the named read shortcuts.

import std/json
import std/strutils
import std/os

import nimdeco/transport
import nimdeco/opcodes

export transport, opcodes

type
  Credentials* = object
    host*: string
    port*: int
    email*: string
    password*: string
    hostKeySha256*: string ## sha256 hex of the router's SSH host key blob

  DecoClient* = ref object
    t*: DecoTransport
    creds: Credentials ## remembered so `connect` can run after construction

proc defaultPort*(): int = TmpPort

proc defaultHost*(): string = "192.168.68.1"

const CredFile* = "~/.config/nimdeco/credentials"

proc loadCredentials*(path = "", quiet = false): Credentials =
  ## Credentials from the environment (DECO_HOST, DECO_PORT, DECO_EMAIL,
  ## DECO_PASSWORD, DECO_HOST_KEY_SHA256), falling back to a JSON file at
  ## `~/.config/nimdeco/credentials` (chmod 600 recommended).
  ##
  ## The email's *case matters*: the Deco username is hex(sha1(email)) and the
  ## router rejects a differently-cased address as an invalid username.
  result = Credentials(host: defaultHost(), port: defaultPort())
  let envHost = getEnv("DECO_HOST")
  if envHost.len > 0:
    result.host = envHost
  let envPort = getEnv("DECO_PORT")
  if envPort.len > 0:
    result.port = parseInt(envPort)
  result.email = getEnv("DECO_EMAIL")
  result.password = getEnv("DECO_PASSWORD")
  result.hostKeySha256 = getEnv("DECO_HOST_KEY_SHA256")

  let file = if path.len > 0: path else: expandTilde(CredFile)
  if file.fileExists():
    let doc = parseJson(file.readFile())
    proc pick(key: string): string =
      if doc.hasKey(key) and doc[key].kind == JString: doc[key].getStr() else: ""
    if result.email.len == 0:
      result.email = pick("email")
    if result.password.len == 0:
      result.password = pick("password")
    if result.hostKeySha256.len == 0:
      result.hostKeySha256 = pick("host_key_sha256")
    if envHost.len == 0 and doc.hasKey("host"):
      result.host = pick("host")
    if getEnv("DECO_PORT").len == 0 and doc.hasKey("port") and
        doc["port"].kind == JInt:
      result.port = int(doc["port"].getBiggestInt())
  elif quiet or result.email.len > 0:
    discard # nothing to complain about when the caller passes everything
  elif result.email.len == 0 or result.password.len == 0:
    raise newDecoError("no credentials: set DECO_EMAIL/DECO_PASSWORD or write " &
      file & " ({\"host\": ..., \"email\": ..., \"password\": ..., " &
      "\"host_key_sha256\": ...})")

proc newDecoClient*(creds: Credentials): DecoClient =
  ## Construct without connecting; call `connect` (or `openDeco`) to open the
  ## tunnel. Credentials are remembered so `connect` needs no arguments.
  DecoClient(creds: creds)

proc newDecoClient*(host, email, password: string, hostKeySha256 = "",
                    port = defaultPort()): DecoClient =
  ## Convenience spelling (same shape as the GUI's mock client).
  newDecoClient Credentials(host: host, port: port, email: email,
                            password: password, hostKeySha256: hostKeySha256)

proc openDeco*(c: DecoClient, creds: Credentials, timeoutMs = 10_000) =
  ## Connect, authenticate and ALLOC. Raises DecoError on any failure.
  c.creds = creds
  c.t = newDecoTransport(creds.host, creds.port, timeoutMs, creds.hostKeySha256)
  c.t.connect(creds.email, creds.password)

proc openDeco*(c: DecoClient, timeoutMs = 10_000) =
  ## Connect with the credentials handed to `newDecoClient`.
  c.openDeco(c.creds, timeoutMs)

proc connect*(c: DecoClient, timeoutMs = 10_000) =
  ## Same as `openDeco`, spelled the way the GUI contract asks for.
  c.openDeco(timeoutMs)

proc closeDeco*(c: DecoClient) =
  if c.t != nil:
    c.t.close()
    c.t = nil

proc close*(c: DecoClient) =
  closeDeco(c)

proc isConnected*(c: DecoClient): bool =
  c.t != nil and c.t.isConnected()

proc token*(c: DecoClient): string = c.t.token

proc requestRaw*(c: DecoClient, opcode: int): seq[byte] =
  c.t.requestRaw(opcode)

proc getOp*(c: DecoClient, op: Op): JsonNode =
  ## Read one domain by opcode name (no params: a pure read).
  c.t.call(op.code)

proc get*(c: DecoClient, name: string): JsonNode =
  ## Read one domain by name, e.g. `get("system_info")`.
  let op = findOp(name)
  if op.code < 0:
    raise newDecoError("unknown read opcode: " & name)
  c.t.call(op.code)

proc getSystemInfo*(c: DecoClient): JsonNode = c.get("system_info")
proc getDevices*(c: DecoClient): JsonNode = c.get("device_list")
proc getClients*(c: DecoClient): JsonNode = c.get("client_list")
proc getDhcpLeases*(c: DecoClient): JsonNode = c.get("dhcp_leases")
proc getReservations*(c: DecoClient): JsonNode = c.get("reservations")
proc getWanLan*(c: DecoClient): JsonNode = c.get("wan_lan_status")
proc getWifiBands*(c: DecoClient): JsonNode = c.get("wifi_bands_info")
proc getTimezone*(c: DecoClient): JsonNode = c.get("timezone")

proc snapshotList*(c: DecoClient, categories: openArray[string] = [],
                   errorsAsNull = true): seq[(string, JsonNode)] =
  ## Read every domain (or only those categories) as name -> result pairs, in
  ## opcode order. A domain that fails comes back as `{"__error__": "..."}`
  ## instead of aborting the sweep.
  result = @[]
  for op in ReadOps:
    if categories.len > 0 and op.category notin categories:
      continue
    try:
      result.add (op.name, c.t.call(op.code))
    except CatchableError as e: # a broken domain must not abort the sweep
      if errorsAsNull:
        var err = newJObject()
        err["__error__"] = %e.msg
        result.add (op.name, err)
      else:
        raise

proc snapshot*(c: DecoClient, categories: openArray[string] = [],
               errorsAsNull = true): JsonNode =
  ## `snapshotList` as a JSON object (same order, same `__error__` convention).
  result = newJObject()
  for pair in c.snapshotList(categories, errorsAsNull):
    result[pair[0]] = pair[1]

proc ping*(c: DecoClient): bool =
  ## Cheap liveness probe (system_info); true when the Deco answered.
  try:
    discard c.t.call(0x4001)
    true
  except DecoError:
    false