## unit1: the code of DecoMainForm. The form itself is described in unit1.nif.
##
## The main window: a tree of the Deco read domains (grouped by category, the
## nimdeco ReadOps registry), a report view of the selected domain and the raw
## JSON below it. Connect / Refresh / Snapshot / Write... / Raw... from the
## toolbar.
##
## The backend is nimdeco (read-only): reads go through `deco_session`, the
## write path through `writes.nim` (which refuses — see ../coordination.md).
{.push warning[UnusedImport]: off.}
import std/[json, strutils, tables, sequtils, algorithm, base64]
import nimvcl/prelude
import nimvcl/dsl/formload
# nimrad: imports begin
import nimvcl/controls/edit
import nimvcl/controls/label
import nimvcl/controls/listview
import nimvcl/controls/memo
import nimvcl/controls/panel
import nimvcl/controls/statusbar
import nimvcl/controls/toolbar
import nimvcl/controls/treeview
# nimrad: imports end
{.pop.}

import nimdeco/client
import deco_session
import snapshot_worker
import unit2
import unit3

const keyF5 = Key(0x4000004F) ## SDL_SCANCODE_F5

type
  NodeData = ref object of RootObj
    domain*: string ## the read name; "" on category nodes

loadForm DecoMainForm, "unit1.nif":
  var currentDomain: string
  var pendingDomain: string ## a domain clicked while a sweep was running

var mainForm: DecoMainForm = nil
## The window, so the worker's UI-thread callback can reach it (nil when the
## form is gone).

# ------------------------------------------------------------------ helpers

proc setStatus(self: DecoMainForm, s: string) =
  self.StatusBar1.panels[0].text = s

proc jsonToText(v: JsonNode): string =
  case v.kind
  of JString: v.getStr()
  of JNull: ""
  of JBool: $v.bval
  of JInt, JFloat: $v.num
  else: $v

const b64Keys = ["name", "custom_nickname", "nickname", "ssid"]
## Deco payloads carry nicknames/labels base64-encoded ("b2Jlbg==" = "ben").

proc displayText(key: string, v: JsonNode): string =
  ## The value for display: base64-decoded when the key is a known label and
  ## the decoded text looks readable, the raw value otherwise (kept for
  ## round-tripping).
  result = jsonToText(v)
  if key in b64Keys and result.len > 0:
    try:
      let dec = base64.decode(result)
      var ok = dec.len > 0
      for ch in dec:
        if ord(ch) < 32 and ch notin {'\t', '\n', '\r'}:
          ok = false
          break
      if ok: result = dec
    except CatchableError:
      discard

proc sortedKeys(doc: JsonNode): seq[string] =
  for k in doc.keys.toSeq(): result.add k
  result = algorithm.sorted(result)

# ------------------------------------------------------------------ rendering

proc renderResult(self: DecoMainForm, name: string, doc: JsonNode) =
  ## Show a read result: the raw JSON in the memo, and a report view — the
  ## first array-of-objects field as rows, otherwise key/value pairs.
  if doc.hasKey("__error__"):
    self.JsonMemo.text = doc["__error__"].getStr()
    self.DetailList.items.clear()
    self.DetailList.columns.clear()
    self.setStatus(name & ": not supported on this unit (" &
                     doc["__error__"].getStr() & ")")
    return
  self.JsonMemo.text = doc.pretty
  self.DetailList.items.clear()
  self.DetailList.columns.clear()
  var arrKey = ""
  for k in doc.keys.toSeq():
    let v = doc[k]
    if v.kind == JArray and v.len > 0 and v[0].kind == JObject:
      arrKey = k
      break
  if arrKey.len > 0:
    let arr = doc[arrKey]
    let colKeys = arr[0].sortedKeys()
    for k in colKeys:
      self.DetailList.columns.add(k, 150)
    for item in arr:
      var cells: seq[string]
      for k in colKeys:
        cells.add(if item.hasKey(k): displayText(k, item[k]) else: "")
      self.DetailList.items.add(cells[0], cells[1 .. ^1])
    self.setStatus(name & ": " & $arr.len & " entries (" & arrKey & ")")
  else:
    self.DetailList.columns.add("Key", 240)
    self.DetailList.columns.add("Value", 420)
    for k in doc.sortedKeys():
      self.DetailList.items.add(k, displayText(k, doc[k]))
    self.setStatus(name & ": " & $doc.len & " fields")

proc renderSnapshot*(self: DecoMainForm, s: SnapshotSummary) =
  ## The sweep's summary: one row per domain, with its status and size.
  self.DetailList.items.clear()
  self.DetailList.columns.clear()
  self.DetailList.columns.add("domain", 170)
  self.DetailList.columns.add("category", 90)
  self.DetailList.columns.add("status", 330)
  self.DetailList.columns.add("entries", 70)
  for row in s.rows:
    let status = if row.status == "ok": "ok" else: row.status
    let n = if row.entries > 0: $row.entries else: ""
    self.DetailList.items.add(row.name, [row.category, status, n])
  self.JsonMemo.text = ""
  if s.error.len > 0:
    self.setStatus("Snapshot stopped: " & s.error & " (" & $s.ok & "/" &
                   $s.total & " domains OK)")
  else:
    self.setStatus("Snapshot: " & $s.ok & "/" & $s.total & " domains read OK")

proc loadDomain(self: DecoMainForm, name: string) =
  self.currentDomain = name
  if snapshotRunning():
    # the sweep owns the connection; show this domain when it finishes
    self.pendingDomain = name
    self.setStatus("Snapshot in progress — " & name & " will load when it finishes")
    return
  if not sessionConnected():
    self.JsonMemo.text = ""
    self.DetailList.items.clear()
    self.DetailList.columns.clear()
    self.setStatus("Not connected — fill in the bar above and press Connect")
    return
  try:
    let doc = decoClient.get(name)
    self.renderResult(name, doc)
  except DecoError as e:
    self.JsonMemo.text = "error: " & e.msg
    self.setStatus("Read failed: " & e.msg)

proc snapshotDelivered(s: SnapshotSummary) {.nimcall.} =
  ## UI thread, posted by the worker through `runOnUi`.
  if mainForm == nil: return
  mainForm.renderSnapshot(s)
  let pending = mainForm.pendingDomain
  mainForm.pendingDomain = ""
  if pending.len > 0 and sessionConnected():
    mainForm.loadDomain(pending)

# ------------------------------------------------------------------ tree

proc buildTree(self: DecoMainForm) =
  let root = self.Tree1.items.addChild(nil, "Deco")
  for cat in categories():
    var names: seq[string]
    for op in ReadOps:
      if op.category == cat: names.add op.name
    names = algorithm.sorted(names)
    let catNode = root.addChild(cat.capitalizeAscii() & "  (" & $names.len & ")")
    for name in names:
      let n = catNode.addChild(name)
      n.data = NodeData(domain: name)
    catNode.expand()
  root.expand()

# ------------------------------------------------------------------ events

proc FormCreate(self: DecoMainForm, sender: Control) =
  # one flexible panel; the last one takes the remaining width
  self.StatusBar1.addPanel("Ready — nimdeco read-only client; press Connect")
  # prefill from the stored credentials (env or ~/.config/nimdeco/credentials)
  try:
    let creds = loadCredentials(quiet = true)
    if creds.host.len > 0: self.HostEdit.text = creds.host
    if creds.email.len > 0: self.EmailEdit.text = creds.email
    if creds.password.len > 0: self.PassEdit.text = creds.password
    if creds.hostKeySha256.len > 0: self.KeyEdit.text = creds.hostKeySha256
  except CatchableError:
    discard
  self.buildTree()
  mainForm = self
  self.onKeyDown = proc(s: Control, k: var Key, sh: ShiftState) =
    if k == keyF5:
      k = Key(0)
      if self.currentDomain.len > 0: self.loadDomain(self.currentDomain)

proc FormClose(self: DecoMainForm, sender: Form, action: var CloseAction) =
  # the worker must be gone before the connection it is reading from goes away
  stopSnapshot()
  mainForm = nil
  closeSession()
  action = caFree

proc Tree1Change(self: DecoMainForm, sender: Control, node: TreeNode) =
  if node == nil or node.data == nil: return
  let nd = NodeData(node.data)
  if nd.domain.len > 0:
    self.loadDomain(nd.domain)

proc TbConnectClick(self: DecoMainForm, sender: Control) =
  let host = self.HostEdit.text.strip()
  let email = self.EmailEdit.text.strip()
  let pass = self.PassEdit.text
  if host.len == 0 or email.len == 0 or pass.len == 0:
    discard messageDlg("Host, email and password are all required.", mtWarning, {mbOK})
    return
  self.setStatus("Connecting to " & host & " ...")
  try:
    connectSession(host, email, pass, self.KeyEdit.text.strip())
  except DecoError as e:
    self.setStatus("Connect failed: " & e.msg)
    discard messageDlg("Connect failed: " & e.msg, mtError, {mbOK})
    return
  self.setStatus("Connected to " & host & " as " & email)
  if self.currentDomain.len > 0:
    self.loadDomain(self.currentDomain)

proc TbDisconnectClick(self: DecoMainForm, sender: Control) =
  if not sessionConnected(): return
  closeSession()
  self.setStatus("Disconnected")
  self.JsonMemo.text = ""
  self.DetailList.items.clear()

proc TbRefreshClick(self: DecoMainForm, sender: Control) =
  if self.currentDomain.len > 0:
    self.loadDomain(self.currentDomain)

proc TbSnapshotClick(self: DecoMainForm, sender: Control) =
  if not sessionConnected():
    discard messageDlg("Connect first.", mtInformation, {mbOK})
    return
  # the sweep (~73 reads over one login, ~25 s on a real Deco) runs on a
  # worker thread; `snapshotDelivered` renders the summary on the UI thread
  if not startSnapshot(snapshotDelivered):
    self.setStatus("A snapshot is already running — please wait")
    return
  self.setStatus("Sweeping " & $ReadOps.len & " domains over one login in the background ...")

proc TbWriteClick(self: DecoMainForm, sender: Control) =
  if not sessionConnected():
    discard messageDlg("Connect first.", mtInformation, {mbOK})
    return
  let dlg = newDecoWriteForm()
  discard dlg.showModal()

proc TbRawClick(self: DecoMainForm, sender: Control) =
  if not sessionConnected():
    discard messageDlg("Connect first.", mtInformation, {mbOK})
    return
  let dlg = newDecoRawForm()
  discard dlg.showModal()

proc TbQuitClick(self: DecoMainForm, sender: Control) =
  Application.terminate()
