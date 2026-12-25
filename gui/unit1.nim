## unit1: the code of DecoMainForm. The form itself is described in unit1.nif.
##
## The main window: a tree of the Deco read domains (grouped by category, the
## nimdeco ReadOps registry), a report view of the selected domain and the raw
## JSON below it. Connect / Refresh / Snapshot / Write... / Raw... from the
## toolbar.
##
## The backend is nimdeco (read-only): reads go through `deco_session`, the
## write path through `writes.nim` (which refuses: nimdeco is read-only).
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

  Cell = object
    text: string        ## what the report view shows
    num: float64        ## sort value when `isNum`
    isNum: bool         ## true when the JSON value was a number

  RowData = ref object of RootObj
    cells: seq[Cell]    ## one per column, for the header-click sort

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

# ------------------------------------------------------------------ sorting

proc textCell(s: string): Cell = Cell(text: s)

proc numCell(text: string, num: float64): Cell =
  Cell(text: text, num: num, isNum: true)

proc valueCell(disp: string, v: JsonNode): Cell =
  ## A cell that sorts numerically when the JSON value is a number
  ## (555 before 91234567), as text otherwise.
  if v != nil and v.kind in {JInt, JFloat}:
    numCell(disp, v.getFloat())
  else:
    textCell(disp)

proc cmpCell(a, b: Cell): int =
  if a.isNum and b.isNum: system.cmp(a.num, b.num)
  else: cmpIgnoreCase(a.text, b.text)

proc clearTable(self: DecoMainForm) =
  ## Drop the rows and columns and forget the sort (a new domain, new data).
  self.DetailList.items.clear()
  self.DetailList.columns.clear()
  self.DetailList.sortColumn = -1
  self.DetailList.sortOrder = soNone

proc addRow(self: DecoMainForm, cells: seq[Cell]) =
  ## One report row; the cells stay on the item so the header can sort them.
  if cells.len == 0: return
  var disp: seq[string]
  for c in cells: disp.add c.text
  let item = self.DetailList.items.add(disp[0], disp[1 .. ^1])
  item.data = RowData(cells: cells)

proc sortItemsBy*(self: DecoMainForm, col: int, order: listview.SortOrder) =
  ## Sorts the rows by column `col` (numbers numerically, text case-insensitive)
  ## and shows the arrow in the header.
  self.DetailList.sortColumn = col
  self.DetailList.sortOrder = order
  if order == soNone: return
  self.DetailList.sortItems(proc(a, b: ListItem): int =
    let ra = cast[RowData](a.data)
    let rb = cast[RowData](b.data)
    if ra == nil or rb == nil or col < 0 or col >= ra.cells.len or
       col >= rb.cells.len:
      return 0
    result = cmpCell(ra.cells[col], rb.cells[col])
    if order == soDescending: result = -result)

proc DetailListColumnClick(self: DecoMainForm, sender: Control,
                           column: ListColumn) =
  ## A press on a column header: sort by it; press it again to reverse.
  if column == nil: return
  let col = column.index
  var order = soAscending
  if self.DetailList.sortColumn == col and
     self.DetailList.sortOrder == soAscending:
    order = soDescending
  self.sortItemsBy(col, order)

# ------------------------------------------------------------------ rendering

proc renderResult(self: DecoMainForm, name: string, doc: JsonNode) =
  ## Show a read result: the raw JSON in the memo, and a report view — the
  ## first array-of-objects field as rows, otherwise key/value pairs.
  if doc.hasKey("__error__"):
    self.JsonMemo.text = doc["__error__"].getStr()
    self.clearTable()
    self.setStatus(name & ": not supported on this unit (" &
                     doc["__error__"].getStr() & ")")
    return
  self.JsonMemo.text = doc.pretty
  self.clearTable()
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
      var cells: seq[Cell]
      for k in colKeys:
        if item.hasKey(k):
          cells.add valueCell(displayText(k, item[k]), item[k])
        else:
          cells.add textCell("")
      self.addRow(cells)
    self.setStatus(name & ": " & $arr.len & " entries (" & arrKey & ")")
  else:
    self.DetailList.columns.add("Key", 240)
    self.DetailList.columns.add("Value", 420)
    for k in doc.sortedKeys():
      self.addRow(@[textCell(k), valueCell(displayText(k, doc[k]), doc[k])])
    self.setStatus(name & ": " & $doc.len & " fields")

proc renderSnapshot*(self: DecoMainForm, s: SnapshotSummary) =
  ## The sweep's summary: one row per domain, with its status and size.
  self.clearTable()
  self.DetailList.columns.add("domain", 170)
  self.DetailList.columns.add("category", 90)
  self.DetailList.columns.add("status", 330)
  self.DetailList.columns.add("entries", 70)
  for row in s.rows:
    let status = if row.status == "ok": "ok" else: row.status
    let entries =
      if row.entries > 0: numCell($row.entries, float64(row.entries))
      else: textCell("")
    self.addRow(@[textCell(row.name), textCell(row.category), textCell(status),
                  entries])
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
    self.clearTable()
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
  self.clearTable()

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

proc demoFill*(self: DecoMainForm) =
  ## For the README screenshot (NIMVCL_SHOTFORM=client): a made-up connection
  ## bar and a made-up `client_list` result. Nothing here comes from the
  ## stored credentials or from a real router — the committed screenshot must
  ## not leak either.
  self.HostEdit.text = "192.168.68.1"
  self.EmailEdit.text = "demo@example.com"
  self.PassEdit.text = "not-a-real-password"
  self.KeyEdit.text = ""
  self.StatusBar1.panels[0].text = "Ready — press Connect"
  # selecting the node also walks the tree to it (expands + scrolls)
  let node = self.Tree1.items.find("client_list")
  if node != nil: self.Tree1.selected = node
  let doc = parseJson("""
{
 "priority_count_max": 16,
 "client_list": [
  {
   "mac": "02-00-00-1A-2B-3C",
   "ip": "192.168.68.50",
   "name": "bGFwdG9w",
   "client_type": "notebook",
   "online": true,
   "interface": "main",
   "wire_type": "wireless"
  },
  {
   "mac": "02-00-00-4D-5E-6F",
   "ip": "192.168.68.51",
   "name": "cGhvbmU=",
   "client_type": "phone",
   "online": true,
   "interface": "main",
   "wire_type": "wireless"
  },
  {
   "mac": "02-00-00-7A-8B-9C",
   "ip": "192.168.68.52",
   "name": "dHY=",
   "client_type": "tv",
   "online": true,
   "interface": "main",
   "wire_type": "wireless"
  },
  {
   "mac": "02-00-00-AD-BE-CF",
   "ip": "192.168.68.53",
   "name": "cHJpbnRlcg==",
   "client_type": "printer",
   "online": false,
   "interface": "main",
   "wire_type": "wired"
  }
 ]
}
""")
  self.renderResult("client_list", doc)
