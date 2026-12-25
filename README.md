# nimdeco

Read-only client for **TP-Link Deco** mesh routers: it speaks the Deco app's
proprietary TMP protocol directly, from your LAN, without the cloud and
without the web UI (the classic API is disabled on current firmware).

Nim port of [`pydeco`](~/projects/pydeco). The SSH layer is
[`nssh`](~/projects/nssh) — no OpenSSL, no paramiko.

```
nimdeco ──> SSH/dropbear :20001 ──> direct-tcpip ──> 127.0.0.1:20002 (TMPd)
```

## Why read-only

The device is a real router that a mistake can take down, and dropbear counts
failed logins (`remainAttempts`) against a lockout. So:

- The opcode table contains **reads only**; pydeco's WRITE table was never
  ported, and `nimdeco` has no `set`.
- A request carrying `params` is refused unless the opcode is declared a read
  (reads may carry a filter, like pydeco's `get(name, params)`). Reaching a
  write additionally needs `-d:nimdecoAllowWrites`, which is **not** set in
  `nim.cfg` and should never be.
- Exactly **one** password attempt per connection; no retry loop.
- The SSH host key is pinned by SHA-256 (`DECO_HOST_KEY_SHA256`). Without a
  pin you get a loud warning rather than silent trust.

## Build

```sh
nimble build          # -> ./nimdeco
nimble test           # offline framing/opcode/fixture tests, no network
nim c --hints:off -o:/tmp/nimdeco src/nimdeco.nim
```

Dependencies resolve from the sibling workspace via `nim.cfg`
(`--path:../nssh/src`) and need `-d:nsshPureRsa`, because nssh's default RSA
verification path links OpenSSL.

`nssh` must have ECDSA host-key support: this Deco's dropbear offers only
`ecdsa-sha2-nistp521` and `ssh-rsa`, never ed25519. That support (including
dropbear's non-standard `mpint r || mpint s` signature encoding, as opposed to
OpenSSH's SEC1 DER) is implemented in nssh and covered by
`nssh/tests/test_hostkeys_ecdsa.nim`.

## Credentials

Environment, or `~/.config/nimdeco/credentials` (JSON, chmod 600):

```sh
export DECO_HOST=192.168.68.1        # port 20001 unless DECO_PORT says otherwise
export DECO_EMAIL='You@example.org'  # CASE-SENSITIVE
export DECO_PASSWORD='...'
export DECO_HOST_KEY_SHA256='7b6c6f...562526'
```

```json
{"host": "192.168.68.1", "port": 20001, "email": "You@example.org",
 "password": "...", "host_key_sha256": "<64 hex>"}
```

The SSH username is `hex(sha1(email))`. Casing is part of the hash, so
`you@…` and `You@…` are two different users and the wrong one is rejected —
and rejected attempts count toward the lockout. The pin is the SHA-256 of the
server's public key blob; `nimdeco` prints it when you connect unpinned.

## CLI

```
nimdeco list [--category=NAME]     known read opcodes
nimdeco show <name>                one opcode's details
nimdeco ping                       liveness probe
nimdeco info | devices | clients | reservations | leases
nimdeco get <name|0xNNNN>          one domain
nimdeco snapshot [--category=X] [--json] [--out=FILE]
                                   every domain over ONE login
```

`snapshot` is the cheap one: ~73 domains over a single login in ~25 s. About a
third of them answer `business error 12`, which means "this unit has no such
feature" (VPN, USB, cameras, DOH …) — a normal sweep, not a failure.

## Library

```nim
import nimdeco/client                # re-exports transport + opcodes

let c = newDecoClient(loadCredentials())
c.connect()                          # SSH + auth (1 attempt) + ALLOC
defer: c.close()

echo c.get("system_info")            # JsonNode
echo c.get("client_list")            # c.get(name, params) — params = read filter
echo c.t.call(0x4001)                # by opcode
let snap = c.snapshot()              # name -> result, __error__ for failures
for (name, value) in c.snapshotList(["wifi"]): echo name, " ", value
echo c.token                         # 32-hex session token
```

`ReadOps`, `findOp(nameOrCode)`, `categories()` and `op.isLiveConfirmed()`
describe the table without touching the network. `DecoError.code` carries the
business `err` / JSON `error_code` when there is one.

## GUI

The repo also has a desktop GUI (`gui/`, a NimRAD / nimvcl project) that
speaks to the same read-only client — see [gui/README.md](gui/README.md).

![Deco Control GUI](docs/screenshot.png)

- **Domains**: every read opcode of `ReadOps`, grouped by category; picking
  one shows the result as a table and the raw JSON below it. Base64 labels
  (client names, nicknames) are decoded for display, domains the unit does
  not support are shown as such.
- **Sort**: click a column header to sort by it, click again to reverse;
  numbers sort numerically (3, 6, 128).
- **Snapshot**: reads all 73 domains over one login on a worker thread and
  lists one row per domain, so the window stays responsive during the ~25 s
  sweep.
- **Write… / Raw…**: the guarded write dialog (pydeco's confirm +
  allow-unconfirmed checks) and the raw opcode call. Both end at the
  read-only wall: the library refuses writes.
- The connection bar is prefilled from `loadCredentials()`.

```sh
cd gui && nim c -r deco_control.nim     # needs the sibling ../nimvcl checkout
```

The screenshot shows made-up data. `gui/deco_control.nim` also has headless
`--smoke`, `--selftest` and `--selftest-snapshot` flags.

## Protocol notes

- TMP type-5 packet: `[1][1][5][0][len u16][0][0][seq u32][crc u32] + payload`.
  CRC32 runs over the whole packet with the CRC field pre-filled by
  `0x5A6B7C8D`; `seq` starts at 1.
- Business v2: `[1][ver=2][opcode u16][ptype][err][txid u16][crc32 body]
  [total u32][offset u32] + body`. `ptype` 2 = request, 5 = response,
  4 = PULL (ask for the next fragment from `offset`).
- Session: ALLOC (opcode 1, empty body) returns a 32-hex token. Opening
  `direct-tcpip` to `127.0.0.1:20002` **is** the connection — there is no
  application handshake, and sending a type-1 CONNECT corrupts the session.
- Keep-alives (`[1][1][4][0]`) are echoed as they arrive.
- SSH data arrives in whole channel messages, so TMP packets are split and
  glued arbitrarily. `transport.takeTmpPacket` is the pure parser that owns
  that buffering, which is why it is unit-tested rather than inline.

## Verification

Cross-checked against `pydeco` in the same session on an X1500 (hw 1.0,
fw `1.1.7 Build 20240911`): 41/73 domains answer for nimdeco, 40/73 for
pydeco, and **37 of the common ones are byte-identical JSON**. The differences
are live fields (`client_list_speed`, `device_list_speed`, online count) and
one cloud-backed check.

`tests/fixtures/real-snapshot.json` is that capture. It is the ground truth
for response shapes (device names and nicknames are base64) and a test asserts
the opcode table agrees with it.

The fixture values are **anonymised**: MAC addresses, IPs, device ids, SSIDs,
the Wi-Fi passphrase, unit/client names and the DDNS hostname were replaced by
deterministic fakes of the same shape by
`tests/tools/sanitize_snapshot.py` (re-run it on any new capture before adding
it to the repo). Only the response shapes are real.

## Troubleshooting

| symptom | meaning |
|---------|---------|
| `timeout during connect (stuck in phAuth)` | the tunnel stalled before the password; the device was busy. Re-run — but every run is one login attempt against `remainAttempts`. |
| `ssh auth failed` | wrong password **or** wrong email casing. Stop and fix before retrying. |
| `unexpected host key: got …` | the router's key changed (reset/replaced). Pin the new SHA-256. |
| `business error 12` | feature not present on this unit. Expected for many domains. |
| `error_code 1` | the domain exists but refused, usually a cloud-dependent check. |
| `unexpected TMP type N (first bytes: …)` | stream desync; see `takeTmpPacket`. |

Build with `-d:nimdecoTrace` to print every SSH message type, auth event and
received channel chunk.

