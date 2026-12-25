## unit2: the code of DecoWriteForm. The form itself is described in unit2.nif.
##
## The guarded write dialog: pick one of the WRITE operations, edit the JSON
## params, confirm. Mirrors pydeco's `DecoClient.set` guards: a write needs
## the confirmation check, and an opcode only INFERRED from the GET/SET
## pattern (never seen in a capture) needs the extra "allow unconfirmed".
##
## The send itself goes through `writes.nim`, which refuses: nimdeco is a
## read-only client (see ../coordination.md). The guards below are the real
## pydeco ones; the refusal is the library's policy.
{.push warning[UnusedImport]: off.}
import std/[json, strutils, tables, sequtils, algorithm]
import nimvcl/prelude
import nimvcl/dsl/formload
# nimrad: imports begin
import nimvcl/controls/button
import nimvcl/controls/checkbox
import nimvcl/controls/combobox
import nimvcl/controls/label
import nimvcl/controls/memo
# nimrad: imports end
{.pop.}

import nimdeco/client
import decomock_opcodes  # WRITE metadata until nimdeco exports a WriteSpec table
import writes

loadForm DecoWriteForm, "unit2.nif":
  var names: seq[string] ## write name per combo index

proc selectedName(self: DecoWriteForm): string =
  if self.OpCombo.itemIndex >= 0 and self.OpCombo.itemIndex < self.names.len:
    self.names[self.OpCombo.itemIndex]
  else: ""

proc FormCreate(self: DecoWriteForm, sender: Control) =
  self.names.setLen(0)
  var sortedNames: seq[string]
  for name in WRITE.keys.toSeq(): sortedNames.add name
  sortedNames = algorithm.sorted(sortedNames)
  for name in sortedNames:
    let w = WRITE[name]
    self.names.add name
    let tag = if w.confirmed: "confirmed" else: "inferred"
    self.OpCombo.add(name & "   0x" & toHex(w.code, 4) & "   [" & tag & "]")
  self.OpCombo.itemIndex = 0
  self.OpComboChange(self.OpCombo)

proc OpComboChange(self: DecoWriteForm, sender: Control) =
  let name = self.selectedName()
  if name.len == 0: return
  let w = writeByName(name)
  self.OpDoc.caption = w.doc
  self.ParamsMemo.text = w.paramsDoc
  # an inferred opcode needs the extra guard; a confirmed one does not
  self.UnconfirmedCheck.enabled = not w.confirmed
  self.UnconfirmedCheck.checked = false

proc ApplyBtnClick(self: DecoWriteForm, sender: Control) =
  let name = self.selectedName()
  if name.len == 0: return
  var params = newJObject()
  let txt = self.ParamsMemo.text.strip()
  if txt.len > 0:
    try:
      params = parseJson(txt)
    except ValueError as e:
      self.ResultMemo.text = "params are not valid JSON: " & e.msg
      return
  try:
    let answer = applyWrite(name, params,
                            confirm = self.ConfirmCheck.checked,
                            allowUnconfirmed = self.UnconfirmedCheck.checked)
    self.ResultMemo.text = "OK — " & answer.pretty
  except DecoError as e:
    self.ResultMemo.text = "Refused: " & e.msg

proc CancelBtnClick(self: DecoWriteForm, sender: Control) =
  self.modalResult = mrCancel