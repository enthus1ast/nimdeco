# Deco Control GUI

A NimRAD / [nimvcl](../../nimvcl) GUI for controlling TP-Link Deco mesh
routers, oriented on [pydeco](../../pydeco)'s functionality. It is
**functional**: it talks to the real [nimdeco](../src) client over SSH/TMP.
nimdeco is deliberately **read-only**, so the write dialog enforces pydeco's
guards and then the send is refused by policy — the UI never pretends a write
happened.

![Deco Control GUI](../docs/screenshot.png)

## What it does (mirrors pydeco)

- **Connection bar**: host, TP-Link account email, password, optional host-key
  pin — prefilled from `loadCredentials()` (env `DECO_*` or
  `~/.config/nimdeco/credentials`).
- **Domain tree**: every read opcode of nimdeco's `ReadOps` registry (73
  domains in 11 categories), grouped by `category`.
- **Report view + raw JSON**: pick a domain, see its result as a table (the
  first array-of-objects field becomes rows) and the raw JSON response below.
  Click a column header to sort by it, click again to reverse; numbers sort
  numerically, text case-insensitively, and the arrow shows the order. Base64
  nicknames (`name`, `custom_nickname`, …) are decoded for display; domains the
  unit does not support (`__error__`) render as a message.
- **Snapshot**: read every domain over one login (~25 s on a real Deco). The
  sweep runs on a **worker thread** (`snapshot_worker.nim`), so the window
  keeps repainting; the summary (one row per domain: category, status, size)
  arrives on the UI thread through nimvcl's `runOnUi`. While a sweep is in
  flight the connection belongs to the worker: a domain click is remembered
  and loaded when the sweep finishes.
- **Write... dialog**: the 45 write operations (metadata generated from
  pydeco's `opcodes.py`) with pydeco's guards — confirmation required, and
  opcodes never seen in a capture need the extra "allow unconfirmed". The
  send goes through `writes.nim`, which refuses: *writes are not implemented
  in nimdeco — read-only client*.
- **Raw... dialog**: an arbitrary opcode with JSON params, like pydeco's
  `DecoClient.raw`. The transport refuses `params` on anything outside the
  read table, so writes cannot sneak through here either.

## Files

| File | What |
|---|---|
| `deco_control.nimproj` | the NimRAD project (open it with **File > Open Project...**) |
| `deco_control.nim` | main program (`--smoke`, `--selftest`, screenshot hooks) |
| `unit1.nif` / `unit1.nim` | main form: tree + report + raw JSON |
| `unit2.nif` / `unit2.nim` | the guarded write dialog |
| `unit3.nif` / `unit3.nim` | the raw opcode dialog |
| `deco_session.nim` | the live session seam (`connectSession` / `closeSession` / `requireClient`) |
| `snapshot_worker.nim` | the full-domain sweep on a worker thread, delivered back via `runOnUi` |
| `writes.nim` | the write path: pydeco's guards, then the policy refusal |
| `decomock_opcodes.nim` | WRITE/PUSH metadata + `nameByCode`, **generated** from pydeco's `opcodes.py` |
| `tools/gen_opcodes.py` | the generator: `python3 tools/gen_opcodes.py <pydeco>/src/pydeco/opcodes.py > decomock_opcodes.nim` |

Reads use nimdeco directly (`DecoClient.get` / `snapshotList`, `ReadOps`,
`findOp`, `categories`). `decomock_opcodes.nim` only supplies the write-side
metadata until nimdeco exports a data-only `WriteSpec` table.

## Build and run

```sh
nim c -r deco_control.nim          # gui/nim.cfg adds nimvcl; the root nim.cfg
                                   # adds --path:src, --path:../nssh/src, -d:nsshPureRsa
```

Headless checks (no display needed):

```sh
nim c --outdir:build deco_control.nim
./build/deco_control --smoke            # show, paint one frame, exit
./build/deco_control --selftest         # live: connect + read system_info, exit 0
./build/deco_control --selftest-snapshot  # live: worker-thread sweep, print summary
NIMVCL_SCREENSHOT=/tmp/deco.png ./build/deco_control
NIMVCL_SCREENSHOT=/tmp/write.png NIMVCL_SHOTFORM=write ./build/deco_control
NIMVCL_SCREENSHOT=/tmp/raw.png NIMVCL_SHOTFORM=raw ./build/deco_control
NIMVCL_SCREENSHOT=/tmp/snap.png NIMVCL_SHOTFORM=snap ./build/deco_control
# the README shot: made-up credentials + client_list (no stored creds, no router)
NIMVCL_SCREENSHOT=../docs/screenshot.png NIMVCL_SHOTFORM=client ./build/deco_control
```

## NimRAD designer notes

A `.nif` property must be in nimvcl's **property registry** (`dsl/props_std.nim`)
for the NimRAD form designer to load the unit. `loadForm` at compile time only
emits plain assignments, so a plain accessor pair (`showClippedHints` on
`ListView`) compiles and runs fine but makes the designer refuse the whole
form with `class \`ListView\` has no property \`showClippedHints\`` (and an
empty design surface). Keep `.nif` properties to registered ones; set the
rest from code in the unit's `.nim`.

## TODO

- Live summary header from `system_info` + `device_list`.
- Switch the write dialog's metadata to nimdeco's `WriteSpec` when it lands.