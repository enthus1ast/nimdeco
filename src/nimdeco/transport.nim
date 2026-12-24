# Deco TMP transport: SSH (dropbear) + TMP type-5 / business-v2 framing.
# Nim port of `pydeco/src/pydeco/transport.py`, using nssh as the SSH client.
#
# Protocol (reverse-engineered from the TP-Link Deco app, verified against a
# captured live session and a real X1500):
#
# * SSH dropbear on TCP/20001. Password auth:
#     username = hex(sha1(account email))   # NOTE: case-sensitive email!
#     password = the account password
#   The Deco counts failed logins, so we make exactly ONE attempt.
# * A `direct-tcpip` channel to `127.0.0.1:20002` (the local TMP daemon behind
#   dropbear). **No application handshake**: opening the channel *is* the
#   connection. Sending a type-1 CONNECT `[1,1,1,0]` corrupts the session.
# * TMP type-5 framing (16-byte header, big-endian):
#     [1][1][5][0][len u16][0][0][seq u32][crc u32] + payload
#   The CRC field is first filled with 0x5A6B7C8D; CRC32 is then computed over
#   the whole packet and written back at offset 12. `seq` starts at 1.
# * business v2 framing (20-byte header):
#     [1][ver=2][opcode u16][ptype][err][txid u16][crc u32][total u32][offset u32] + body
#     ptype: 2 = request (PUSH), 5 = response, 4 = PULL (next fragment)
#     crc = CRC32 of the body (0 when empty); txid starts at 0, per request.
# * Sequence: ALLOC (opcode 1, empty body) -> 32-hex token (kept, never
#   resent); every request then gets its ptype-5 response matched by txid.
#
# nssh is async (event loop + callbacks), so this module bridges to a
# synchronous request/response API: `pump()` drives the loop until the awaited
# condition holds. Writes are refused unless nimdeco is built with
# `-d:nimdecoAllowWrites` (the port is intended for read-only use).

import std/json
import std/monotimes
import std/sequtils
import std/strutils
import std/tables

import nimcypher/hash as hashApi

import nssh/client
import nssh/auth
import nssh/channel
import nssh/auth as authMod

import crc32
import opcodes

const
  TmpPort* = 20001                  ## dropbear on the Deco
  TmpLocalHost* = "127.0.0.1"       ## TMP daemon behind dropbear
  TmpLocalPort* = 20002
  CrcPlaceholder* = 0x5A6B7C8D'u32  ## magic in the CRC field while hashing
  VerBiz* = 2                       ## business header version
  PtPush* = 2                       ## request
  PtResp* = 5                       ## response
  PtPull* = 4                       ## continuation request
  OpAlloc* = 0x0001                 ## session ALLOC
  TmpTypeKeepAlive* = 4
  TmpTypeConnAck* = 2
  TmpTypeData* = 5

type
  DecoError* = object of CatchableError
    code*: int ## business `err` / JSON `error_code`, or -1

  Phase* = enum
    phNew          ## not connected yet
    phHandshake    ## SSH KEX running
    phAuth         ## userauth running
    phChannel      ## direct-tcpip open in flight
    phReady        ## channel open, ALLOC not yet done
    phRequest      ## a request is in flight
    phClosed

  DecoTransport* = ref object
    host*: string
    port*: int
    hostKeySha256*: string ## expected sha256 hex of the server key blob ("") = don't pin
    timeoutMs*: int
    cli: SshClient
    auth: AuthClient
    mux: ChannelMux
    chanId: uint32
    seqNo: uint32       ## TMP sequence, starts at 1
    txid: uint16        ## business txid, starts at 0
    phase*: Phase
    token*: string      ## ALLOC token (32 hex chars)
    errMsg: string
    outQ: seq[seq[byte]]  ## auth/channel packets to send on the next pump
    rx: seq[byte]        ## bytes of the TMP packet currently being read
    rxNeed: int          ## bytes still wanted (0 = read header first)
    respBody: seq[byte]  ## completed response body for the in-flight txid
    respTotal: int
    respTxid: int
    closed: bool

proc newDecoError*(msg: string, code = -1): ref DecoError =
  result = new(ref DecoError)
  result.msg = msg
  result.code = code
  result.name = "DecoError"

# ── small helpers ─────────────────────────────────────────────────────────────

proc nowMs*(): int64 =
  ## Wall-clock-free monotonic milliseconds.
  getMonoTime().ticks div 1_000_000

proc hexOf(bytes: openArray[byte]): string =
  const digits = "0123456789abcdef"
  for b in bytes:
    result.add(digits[int(b shr 4)])
    result.add(digits[int(b and 15)])

proc bytesToStr*(b: openArray[byte]): string =
  ## Exact-length byte seq to string (no NUL padding, no reallocation games).
  result = newString(b.len)
  if b.len > 0:
    copyMem(addr result[0], unsafeAddr b[0], b.len)

proc sha1Hex*(s: string): string =
  ## hex(sha1(s)) — the Deco SSH username is sha1 of the account email.
  ## Case matters: "David@x.org" and "david@x.org" give different usernames,
  ## and the router logs the wrong-cased one as "invalid username".
  hexOf(hashApi.sha1(s))

proc sha256Hex*(bytes: openArray[byte]): string =
  hexOf(hashApi.sha256(bytes))

proc be16*(v: int): array[2, byte] =
  result[0] = byte((v shr 8) and 0xFF)
  result[1] = byte(v and 0xFF)

proc be32*(v: int | uint32): array[4, byte] =
  let u = uint32(v)
  result[0] = byte((u shr 24) and 0xFF)
  result[1] = byte((u shr 16) and 0xFF)
  result[2] = byte((u shr 8) and 0xFF)
  result[3] = byte(u and 0xFF)

proc readBe16*(b: openArray[byte], off: int): int =
  (int(b[off]) shl 8) or int(b[off + 1])

proc readBe32*(b: openArray[byte], off: int): uint32 =
  (uint32(b[off]) shl 24) or (uint32(b[off + 1]) shl 16) or
  (uint32(b[off + 2]) shl 8) or uint32(b[off + 3])

# ── framing ───────────────────────────────────────────────────────────────────

proc frameTmp5*(payload: openArray[byte], seqNo: uint32): seq[byte] =
  ## TMP type-5 packet: 16-byte header with a CRC32 over the whole packet
  ## (computed with the placeholder in the CRC field), then the payload.
  var head: array[12, byte]
  head[0] = 1
  head[1] = 1
  head[2] = 5
  head[3] = 0
  let len = be16(payload.len)
  head[4] = len[0]
  head[5] = len[1]
  head[6] = 0
  head[7] = 0
  let sq = be32(seqNo)
  head[8] = sq[0]
  head[9] = sq[1]
  head[10] = sq[2]
  head[11] = sq[3]
  result = @[]
  result.add(head)
  let ph = be32(CrcPlaceholder)
  result.add(ph)
  result.add(payload)
  let crc = crc32.crc32(result)
  let cb = be32(crc)
  result[12] = cb[0]
  result[13] = cb[1]
  result[14] = cb[2]
  result[15] = cb[3]

proc frameBiz*(opcode: int, ptype: int, body: openArray[byte], txid: int,
               offset = 0): seq[byte] =
  ## business-v2 packet: 20-byte header, CRC32 over the body (0 if empty).
  let crc = if body.len > 0: crc32.crc32(body) else: 0'u32
  var h: array[20, byte]
  h[0] = 1
  h[1] = byte(VerBiz)
  let op = be16(opcode)
  h[2] = op[0]
  h[3] = op[1]
  h[4] = byte(ptype)
  h[5] = 0 # err
  let tx = be16(txid)
  h[6] = tx[0]
  h[7] = tx[1]
  let cc = be32(crc)
  h[8] = cc[0]
  h[9] = cc[1]
  h[10] = cc[2]
  h[11] = cc[3]
  let tot = be32(body.len)
  h[12] = tot[0]
  h[13] = tot[1]
  h[14] = tot[2]
  h[15] = tot[3]
  let off = be32(offset)
  h[16] = off[0]
  h[17] = off[1]
  h[18] = off[2]
  h[19] = off[3]
  result = @[]
  result.add(h)
  result.add(body)

type
  BizPacket* = object
    opcode*: int
    ptype*: int
    err*: int
    txid*: int
    total*: int
    offset*: int
    body*: seq[byte]

proc parseBiz*(payload: openArray[byte]): BizPacket =
  ## Parse one business-v2 packet. Raises DecoError on a short packet.
  if payload.len < 20:
    raise newDecoError("short business packet (" & $payload.len & " bytes)")
  result.opcode = readBe16(payload, 2)
  result.ptype = int(payload[4])
  result.err = int(payload[5])
  result.txid = readBe16(payload, 6)
  result.total = int(readBe32(payload, 12))
  result.offset = int(readBe32(payload, 16))
  result.body = payload[20 .. ^1].toSeq()

# ── TMP stream parsing (pure, no I/O) ─────────────────────────────────────────

type
  TmpKind* = enum
    tkNone      ## buffer does not hold a whole packet yet
    tkKeepAlive ## [1][1][4][0]: echo it straight back
    tkConnAck   ## [1][1][2][0]: stray connection ACK, ignore
    tkData      ## type 5: `payload` is the business framing to parse

proc takeTmpPacket*(buf: var seq[byte]): tuple[kind: TmpKind, payload: seq[byte]] =
  ## Consume the next complete TMP packet from `buf`.
  ##
  ## Wire layout: every packet starts with [1][1][type][0]; type 5 continues
  ## with [len u16][0][0][seq u32][crc u32] and then `len` payload bytes,
  ## while keep-alives and connection ACKs are just that 4-byte prefix.
  ## SSH hands us channel data in whole messages, so packets arrive split
  ## across reads and glued together in one; `tkNone` means "ask again later"
  ## and leaves the buffer untouched. `seq`/`crc` in the header are skipped,
  ## not validated: the peer's CRC is computed over the packet with the
  ## placeholder in place and pydeco does not check it either.
  result.payload = @[]
  if buf.len < 4:
    return (kind: tkNone, payload: result.payload)
  case buf[2]
  of TmpTypeKeepAlive:
    buf.delete(0 .. 3)
    return (kind: tkKeepAlive, payload: result.payload)
  of TmpTypeConnAck:
    buf.delete(0 .. 3)
    return (kind: tkConnAck, payload: result.payload)
  of TmpTypeData:
    if buf.len < 16:
      return (kind: tkNone, payload: result.payload)
    let length = readBe16(buf, 4)
    if buf.len < 16 + length:
      return (kind: tkNone, payload: result.payload)
    let payload = buf[16 ..< 16 + length].toSeq()
    buf.delete(0 ..< 16 + length)
    return (kind: tkData, payload: payload)
  else:
    raise newDecoError("unexpected TMP type " & $buf[2] & " (first bytes: " &
      hexOf(buf[0 ..< min(buf.len, 32)]) & ")")

# ── connection ────────────────────────────────────────────────────────────────

proc newDecoTransport*(host: string, port = TmpPort, timeoutMs = 10_000,
                       hostKeySha256 = ""): DecoTransport =
  DecoTransport(host: host, port: port, timeoutMs: timeoutMs,
                hostKeySha256: hostKeySha256, phase: phNew, seqNo: 1,
                txid: 0, chanId: 0)

proc fail(t: DecoTransport, msg: string) =
  t.errMsg = msg
  t.phase = phClosed

proc flush(t: DecoTransport) =
  ## Send whatever the auth/channel layers queued during the last callback.
  if t.cli == nil:
    return
  for p in t.outQ:
    when defined(nimdecoTrace):
      echo "[trace] send ", p.len, " bytes, first=", (if p.len > 0: int(p[0]) else: -1)
    t.cli.sendRaw(p)
  t.outQ = @[]

proc send(t: DecoTransport, data: openArray[byte]) =
  ## Send raw channel data on the TMP channel.
  if t.cli == nil or not t.mux.channels.hasKey(t.chanId):
    raise newDecoError("not connected")
  let n = t.mux.sendData(t.chanId, data)
  t.outQ.add(t.mux.takeOutbox())
  t.flush() # do not wait for the next pump: the peer answers the request
  if n < data.len:
    raise newDecoError("channel window shut (sent " & $n & "/" & $data.len & ")")

proc sendKeepAlive(t: DecoTransport) =
  ## Echo the TMP keep-alive back ([1,1,4,0]). Never blocks: 4 bytes.
  discard t.mux.sendData(t.chanId, [byte(1), byte(1), byte(4), byte(0)])
  t.outQ.add(t.mux.takeOutbox())
  t.flush()

proc pumpOnce(t: DecoTransport, ms = 10) =
  ## Drive the SSH loop once, then flush queued auth/channel packets.
  ## The host-key pin raises from inside `poll` (onHostKey callback), so
  ## failures are folded into the transport state instead of escaping here.
  try:
    t.cli.poll(ms)
  except CatchableError as e:
    if t.phase != phClosed:
      t.fail(e.msg)
    return
  t.flush()

proc wireUp(t: DecoTransport, email, password: string) =
  ## Create the SSH client with callbacks that drive auth + channel mux.
  let pin = t.hostKeySha256.toLowerAscii().strip()
  t.cli = newSshClient(t.host, t.port,
    onHostKey = proc(host: string, port: int, alg: string,
                     blob: seq[byte]): bool {.closure.} =
      # Pin: compare sha256 of the server key blob against the configured one.
      let got = sha256Hex(blob)
      if pin.len == 0:
        echo "nimdeco: WARNING host key not pinned (" & alg & " " & got & ")"
        return true
      if got == pin:
        return true
      raise newDecoError("unexpected host key: got " & got & ", expected " & pin)
    ,
    onReady = proc(c: SshClient) {.closure.} =
      if t.phase == phHandshake:
        t.phase = phAuth
        # authStart queues the SERVICE_REQUEST that dropbear waits for
        # before it will answer anything on the auth path.
        t.auth = initAuthClient(sha1Hex(email), t.cli.session.sessionId,
                                password = password)
        t.auth.authStart()
        t.outQ.add(t.auth.takeOutbox())
        when defined(nimdecoTrace):
          echo "[trace] auth outbox bytes=", t.outQ.len
    ,
    onPacket = proc(c: SshClient, msgType: byte, payload: seq[byte],
                    seqno: uint32) {.closure.} =
      if t.phase == phClosed:
        return
      when defined(nimdecoTrace):
        echo "[trace] msgType=", msgType, " len=", payload.len, " phase=", t.phase
      # The auth state machine owns SERVICE_ACCEPT (6 -- nssh dispatches it
      # as a plain packet, not evReady) plus USERAUTH_* (50..79, RFC 4250).
      if msgType == authMod.MsgServiceAccept or (msgType >= 50 and msgType <= 79):
        let ev = t.auth.authFeed(payload, seqno)
        when defined(nimdecoTrace):
          echo "[trace] auth event kind=", ev.kind, " msg='", ev.message, "'"
        case ev.kind
        of acSuccess:
          t.phase = phChannel
          t.chanId = t.mux.openDirectTcpipChannel(TmpLocalHost, TmpLocalPort)
        of acFailed:
          # One password attempt only: the router locks out after a few failures.
          t.fail("ssh auth failed: " & ev.message)
        else:
          discard
      elif msgType >= 80 and msgType <= 127: # channel messages (RFC 4254)
        for ce in t.mux.feed(payload, seqno):
          case ce.kind
          of cevOpened:
            if ce.localId == t.chanId:
              t.phase = phReady
          of cevOpenFailure:
            t.fail("channel open failed (reason " & $ce.status & ")")
          of cevData:
            if ce.localId == t.chanId:
              when defined(nimdecoTrace):
                echo "[trace] rx channel data ", ce.data.len, " bytes: ",
                  hexOf(ce.data[0 ..< min(ce.data.len, 48)])
              t.rx.add(ce.data)
          of cevEof:
            if t.phase != phClosed:
              t.fail("TMP channel closed by peer")
          of cevClose:
            if t.phase != phClosed:
              t.fail("TMP channel closed")
          else:
            discard
      t.outQ.add(t.auth.takeOutbox())
      t.outQ.add(t.mux.takeOutbox())
    ,
    onError = proc(c: SshClient, msg: string) {.closure.} =
      if t.phase != phClosed:
        t.fail(msg)
    ,
    onDisconnect = proc(c: SshClient, msg: string) {.closure.} =
      if t.phase != phClosed:
        t.fail("ssh disconnected: " & msg)
    )

proc isConnected*(t: DecoTransport): bool = t.phase in {phReady, phRequest}

# ── TMP packet reading ────────────────────────────────────────────────────────

proc readTmp5(t: DecoTransport): seq[byte] =
  ## Read the next TMP packet, answering keep-alives, returning the type-5
  ## payload. Drives the SSH loop until `takeTmpPacket` yields one.
  let deadline = nowMs() + t.timeoutMs.int64
  while true:
    let p = takeTmpPacket(t.rx)
    case p.kind
    of tkData:
      return p.payload
    of tkKeepAlive:
      t.sendKeepAlive() # echo, then keep reading
    of tkConnAck:
      discard # stray connection ACK: drop it and continue
    of tkNone:
      if t.phase == phClosed:
        raise newDecoError(t.errMsg)
      if nowMs() > deadline:
        raise newDecoError("timeout waiting for TMP packet (buffered " &
          $t.rx.len & " bytes)")
      t.pumpOnce()

# ── request/response ──────────────────────────────────────────────────────────

proc nextSeq(t: DecoTransport): uint32 =
  result = t.seqNo
  t.seqNo = t.seqNo + 1

proc nextTxid(t: DecoTransport): int =
  result = int(t.txid)
  t.txid = uint16((int(t.txid) + 1) and 0xFFFF)

proc requestRaw*(t: DecoTransport, opcode: int,
                 params: JsonNode = nil): seq[byte] =
  ## Send a request (PUSH) and return the raw response body, following
  ## PULL continuations. `params != nil` makes this a WRITE: refused unless
  ## nimdeco was built with `-d:nimdecoAllowWrites`.
  if not t.isConnected():
    raise newDecoError("not connected")
  if params != nil:
    # pydeco lets a GET carry `params` as a *filter*; the same bytes sent to a
    # SET opcode is a write. Only opcodes declared in the read table may carry
    # them, so reaching a write needs an explicit, unsupported opcode.
    if findOp(opcode).code < 0 and not defined(nimdecoAllowWrites):
      raise newDecoError("refusing to send params to opcode 0x" &
        toHex(opcode, 4) & ": not a declared read (nimdeco is read-only; " &
        "rebuild with -d:nimdecoAllowWrites to send writes)")
  let tx = t.nextTxid()
  var body: seq[byte] = @[]
  if opcode != OpAlloc:
    var doc = newJObject()
    doc["config_version"] = %nowMs()
    if params != nil:
      doc["params"] = params
    body = @[]
    for ch in $doc: body.add(byte(ch))
  t.phase = phRequest
  let realTx = tx
  t.send(frameTmp5(frameBiz(opcode, PtPush, body, realTx), t.nextSeq()))
  var data: seq[byte] = @[]
  var total = -1
  try:
    while true:
      let p = parseBiz(t.readTmp5())
      if p.txid != realTx: # async push / other transaction: skip
        continue
      if p.err != 0:
        raise newDecoError("business error " & $p.err &
          " (opcode 0x" & toHex(opcode, 4) & ")", p.err)
      if p.ptype != PtResp:
        raise newDecoError("unexpected ptype " & $p.ptype &
          " (opcode 0x" & toHex(opcode, 4) & ")", p.err)
      data.add(p.body)
      total = p.total
      if total == 0 or data.len >= total:
        break
      t.send(frameTmp5(frameBiz(opcode, PtPull, @[], realTx, offset = data.len),
                       t.nextSeq()))
    result = data
  finally:
    if t.phase == phRequest:
      t.phase = phReady

proc call*(t: DecoTransport, opcode: int, params: JsonNode = nil): JsonNode =
  ## Like `requestRaw` but decodes JSON and unwraps `result` / checks
  ## `error_code` (mirrors pydeco's `call`).
  let raw = t.requestRaw(opcode, params)
  if raw.len == 0:
    return newJNull()
  let doc = parseJson(bytesToStr(raw))
  if doc.kind == JObject and doc.hasKey("error_code"):
    let ec = doc["error_code"]
    if ec.kind == JInt and ec.getBiggestInt() != 0:
      raise newDecoError("error_code " & $ec.getInt() &
        " (opcode 0x" & toHex(opcode, 4) & ")", int(ec.getBiggestInt()))
  if doc.kind == JObject and doc.hasKey("result"):
    return doc["result"]
  result = doc

proc close*(t: DecoTransport) =
  ## Best-effort teardown: drop the channel, disconnect, release the loop.
  if t.closed:
    return
  t.closed = true
  t.phase = phClosed
  if t.cli != nil:
    try:
      t.cli.sendDisconnect(11'u32, "bye")
    except CatchableError:
      discard
    try:
      t.cli.close()
    except CatchableError:
      discard
  t.cli = nil

proc connect*(t: DecoTransport, email, password: string) =
  ## Open SSH, authenticate (ONE attempt) and ALLOC the session token.
  if email.len == 0 or password.len == 0:
    raise newDecoError("email and password are required")
  t.phase = phHandshake
  t.mux = initMux(false)
  t.wireUp(email, password)
  let deadline = nowMs() + t.timeoutMs.int64
  while true:
    if t.phase == phReady:
      break
    if t.phase == phClosed:
      let m = t.errMsg
      t.close()
      raise newDecoError(m)
    if nowMs() > deadline:
      let stuckAt = $t.phase
      t.close()
      raise newDecoError("timeout during connect (stuck in " & stuckAt & ")")
    t.pumpOnce()
  # Session token: ALLOC with an empty body.
  t.token = bytesToStr(t.requestRaw(OpAlloc))
