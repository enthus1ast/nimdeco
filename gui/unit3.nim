## unit3: the code of DecoRawForm. The form itself is described in unit3.nif.
##
## The escape hatch: call an arbitrary opcode with JSON params, like pydeco's
## `DecoClient.raw`. The transport guards the send: `params` on anything
## outside the read table is refused (that would be a write), so registered
## writes belong in the guarded Write dialog and unknown opcodes get the
## device's own business error.
{.push warning[UnusedImport]: off.}
import std/[json, strutils, tables]
import nimvcl/prelude
import nimvcl/dsl/formload
# nimrad: imports begin
import nimvcl/controls/button
import nimvcl/controls/edit
import nimvcl/controls/label
import nimvcl/controls/memo
# nimrad: imports end
{.pop.}

import nimdeco/client
import decomock_opcodes  # READ/WRITE/PUSH metadata for the label
import deco_session

loadForm DecoRawForm, "unit3.nif"

proc updateKnown(self: DecoRawForm) =
  let txt = self.OpcodeEdit.text.strip()
  var code = -1
  if txt.len > 0:
    try:
      code = parseHexInt(txt)
    except ValueError:
      code = -1
  if code < 0:
    self.KnownLbl.caption = ""
    return
  let name = nameByCode(code)
  if name.len == 0:
    self.KnownLbl.caption = "unknown opcode"
  elif name in READ:
    self.KnownLbl.caption = "read: " & name & " — " & READ[name].description
  elif name in WRITE:
    self.KnownLbl.caption = "write: " & name & " (use the Write dialog)"
  else:
    self.KnownLbl.caption = "push: " & name

proc FormCreate(self: DecoRawForm, sender: Control) =
  self.updateKnown()

proc OpcodeEditChange(self: DecoRawForm, sender: Control) =
  self.updateKnown()

proc CallBtnClick(self: DecoRawForm, sender: Control) =
  let txt = self.OpcodeEdit.text.strip()
  var code = -1
  try:
    code = parseHexInt(txt)
  except ValueError:
    self.ResultMemo.text = "not a hex opcode: " & txt
    return
  var params: JsonNode = nil
  let ptxt = self.ParamsMemo.text.strip()
  if ptxt.len > 0:
    try:
      params = parseJson(ptxt)
    except ValueError as e:
      self.ResultMemo.text = "params are not valid JSON: " & e.msg
      return
  try:
    # the transport refuses params on anything outside the read table, so a
    # write can only be sent with -d:nimdecoAllowWrites (never in a build)
    let answer = requireClient().t.call(code, params)
    self.ResultMemo.text = answer.pretty
  except DecoError as e:
    self.ResultMemo.text = "error: " & e.msg

proc CloseBtnClick(self: DecoRawForm, sender: Control) =
  self.modalResult = mrCancel