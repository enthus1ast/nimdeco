# Framing/codec tests: the byte-level TMP + business-v2 encoding must match
# pydeco's `transport.py` exactly (the expected hex below was produced by the
# Python implementation, and the sha1 vectors are the ones the Deco itself
# accepted / rejected in its syslog).
#
# No network involved: run with `nim r tests/test_framing.nim`.

import std/json
import std/os
import std/strutils
import std/unittest

import nimdeco/crc32
import nimdeco/transport
import nimdeco/opcodes

proc bytes(s: string): seq[byte] =
  for ch in s: result.add(byte(ch))

proc toHex(b: openArray[byte]): string =
  const digits = "0123456789abcdef"
  for x in b:
    result.add(digits[int(x shr 4)])
    result.add(digits[int(x and 15)])

proc hexToBytes(s: string): seq[byte] =
  for i in countup(0, s.len - 1, 2):
    result.add(byte(parseHexInt(s[i .. i + 1])))

test "crc32 matches zlib":
  check crc32.crc32(bytes("123456789")) == 0xCBF43926'u32
  check crc32.crc32(@[]) == 0x00000000'u32
  check crc32.crc32(bytes("hello")) == 0x3610A686'u32

test "business-v2 ALLOC packet":
  let pkt = frameBiz(OpAlloc, PtPush, @[], 0)
  # [1][2][0001][02][00][0000][crc=0][total=0][offset=0]
  check pkt.len == 20
  check toHex(pkt) ==
    "0102000102000000000000000000000000000000"

test "tmp5 + biz framing matches pydeco":
  # pydeco: _tmp5(_biz(0x0001, PT_PUSH, b'', 0), 1)
  check toHex(frameTmp5(frameBiz(OpAlloc, PtPush, @[], 0), 1)) ==
    "01010500001400000000000150384e94" &
    "0102000102000000000000000000000000000000"
  # pydeco: _tmp5(_biz(0x4001, PT_PUSH, b'', 3), 9)
  check toHex(frameTmp5(frameBiz(0x4001, PtPush, @[], 3), 9)) ==
    "0101050000140000000000097b74c18d" &
    "0102400102000003000000000000000000000000"
  # with a JSON body (total = body length)
  let body = "{\"config_version\":1700000000000}"
  check toHex(frameTmp5(frameBiz(0x4012, PtPush, bytes(body), 7), 12)) ==
    "01010500003400000000000cdf787c7b" &
    "010240120200000735a0220f0000002000000000" &
    "7b22636f6e6669675f76657273696f6e223a313730303030303030303030307d"
  # PULL continuation
  check toHex(frameTmp5(frameBiz(0x4012, PtPull, @[], 7), 13)) ==
    "01010500001400000000000d572a4afd" &
    "0102401204000007000000000000000000000000"

test "crc placeholder is inside the hashed region":
  # The CRC field must be 0x5A6B7C8D while hashing, and hold the final CRC after.
  let pkt = frameTmp5(frameBiz(0x4001, PtPush, @[], 3), 9)
  var withPh = pkt[0 .. 11]
  withPh.add([byte(0x5A), byte(0x6B), byte(0x7C), byte(0x8D)])
  withPh.add(pkt[16 .. ^1])
  check crc32.crc32(withPh) == 0x7B74C18D'u32

test "parseBiz round trip":
  let body = "hi"
  let pkt = frameBiz(0x4012, PtPush, bytes(body), 7)
  let p = parseBiz(pkt)
  check p.opcode == 0x4012
  check p.ptype == PtPush
  check p.err == 0
  check p.txid == 7
  check p.total == 2
  check p.offset == 0
  check p.body == bytes(body)
  # pydeco._parse_biz agrees
  check parseBiz(hexToBytes(
    "010240120200000735a0220f0000002000000000" &
    "7b22636f6e6669675f76657273696f6e223a313730303030303030303030307d")).total == 0x20

test "username is sha1 of the case-sensitive email":
  # The Deco's syslog showed the lower-cased address rejected as "invalid
  # username" and the exact-case one authenticating. (Made-up address: the
  # real account's email and its sha1 usernames must not be in the repo.)
  check sha1Hex("alice@example.com") ==
    "fc2398a73dd54d6237c4fdb58fd7d75347cf5af3"
  check sha1Hex("Alice@Example.com") ==
    "022ffe6981ab59475c1a142b6fd58f32857b500f"

test "opcode table":
  check ReadOps.len == 73
  check findOp("system_info").code == 0x4001
  check findOp("SYSTEM_INFO").code == 0x4001
  check findOp(0x40C0).name == "reservations"
  check findOp("nope").code == -1
  check findOp("client_list").isLiveConfirmed()
  check not findOp("speedtest").isLiveConfirmed()
  # categories must be sorted and non-empty
  let cats = categories()
  check cats.len > 0
  check cats[0] < cats[^1]

test "no write opcodes in the read table":
  # Guard against a WRITE opcode creeping into the read-only table.
  for op in ReadOps:
    check op.code >= 0x4000
    check op.name.find("_set") == -1
    check op.name.find("_add") == -1
    check op.name.find("_remove") == -1

test "takeTmpPacket consumes whole TMP packets":
  let token = "683c53ceffa5b7838f39010203040506"
  let resp = frameTmp5(frameBiz(OpAlloc, PtResp, bytes(token), 0), 1)
  check resp.len == 68
  var buf = resp
  let p = takeTmpPacket(buf)
  check p.kind == tkData
  check p.payload.len == 52
  check parseBiz(p.payload).opcode == OpAlloc
  check parseBiz(p.payload).ptype == PtResp
  check p.payload[20 .. ^1] == bytes(token)
  check buf.len == 0
  # Byte at a time: nothing is reported until the very last byte lands, and the
  # buffer is untouched in between. The first reader cut the packet after the
  # 4-byte prefix and swallowed 12 header bytes as payload, which surfaced as
  # "unexpected TMP type 48" (an ASCII digit) on the ALLOC reply.
  var slow: seq[byte] = @[]
  var got = 0
  for i in 0 ..< resp.len:
    slow.add(resp[i])
    let q = takeTmpPacket(slow)
    if q.kind == tkNone:
      check slow.len == i + 1
    else:
      check q.kind == tkData
      check i == resp.len - 1
      check q.payload == resp[16 .. ^1]
      got += 1
  check got == 1
  check slow.len == 0
  # Every short prefix of a packet is "ask again later", buffer intact.
  for n in 0 ..< resp.len:
    var part = resp[0 ..< n]
    check takeTmpPacket(part).kind == tkNone
    check part.len == n

test "takeTmpPacket splits glued packets":
  let token = "683c53ceffa5b7838f39010203040506"
  let first = frameTmp5(frameBiz(OpAlloc, PtResp, bytes(token), 0), 1)
  let second = frameTmp5(frameBiz(0x4001, PtResp, bytes("x"), 3), 2)
  var two = first & second
  let a = takeTmpPacket(two)
  check a.kind == tkData
  check a.payload.len == 52
  let b = takeTmpPacket(two)
  check b.kind == tkData
  check b.payload.len == 21
  check b.payload == frameBiz(0x4001, PtResp, bytes("x"), 3)
  check two.len == 0

test "takeTmpPacket handles keep-alives and stray acks":
  # Both are the bare 4-byte prefix and carry no payload.
  var ka = @[byte(1), byte(1), byte(4), byte(0)]
  ka.add(frameTmp5(frameBiz(OpAlloc, PtResp, @[], 0), 1))
  let k = takeTmpPacket(ka)
  check k.kind == tkKeepAlive
  check k.payload.len == 0
  check takeTmpPacket(ka).kind == tkData # the keep-alive did not eat into it
  var ca = @[byte(1), byte(1), byte(2), byte(0)]
  check takeTmpPacket(ca).kind == tkConnAck
  check ca.len == 0
  # An unknown type is fatal and reports the offending bytes.
  var bad = @[byte(1), byte(1), byte(48), byte(0)]
  expect DecoError:
    discard takeTmpPacket(bad)

const SnapshotFixture* = currentSourcePath().parentDir / "fixtures" /
  "real-snapshot.json"

test "live snapshot fixture agrees with the opcode table":
  # tests/fixtures/real-snapshot.json is a full read sweep taken from this
  # library against a real X1500, cross-checked against pydeco in the same
  # session: 37 domains byte-identical, 3 differing only in live fields, and
  # `firmware` where only one of the two clients got an answer. It is the
  # ground truth for what a domain actually returns -- the GUI must not guess
  # key names.
  # The values are anonymised (tests/tools/sanitize_snapshot.py: fake MACs,
  # IPs, device ids, SSIDs, passphrase, names); the shapes are untouched.
  # (nimdeco 41 ok / 32 error, pydeco 40 ok / 33 error.)
  check fileExists(SnapshotFixture)
  let doc = parseJson(readFile(SnapshotFixture))
  check doc.len == ReadOps.len
  for name, value in doc.pairs:
    check findOp(name).code >= 0 # no orphan domains in the capture
    check value.kind == JObject
  for op in ReadOps:
    check doc.hasKey(op.name) # every declared read was probed
  # A GUI needs these to come back with data, not an error.
  for name in ["system_info", "device_list", "client_list", "reservations",
               "dhcp_leases", "wan_lan_status", "wifi_bands_info"]:
    check doc.hasKey(name)
    check not doc[name].hasKey("__error__")
  # business error 12 means "this unit has no such feature", and the sweep
  # legitimately hits it ~32 times; record the shape so regressions stand out.
  var errs = 0
  for name, value in doc.pairs:
    if value.hasKey("__error__"):
      errs += 1
  check errs > 20 and errs < 40

test "be readers/writers":
  check be16(0x1234) == [byte(0x12), byte(0x34)]
  check be32(0x12345678'u32) == [byte(0x12), byte(0x34), byte(0x56), byte(0x78)]
  check readBe16([byte(0x00), byte(0x14)], 0) == 20
  check readBe32([byte(0x00), byte(0x00), byte(0x00), byte(0x01)], 0) == 1