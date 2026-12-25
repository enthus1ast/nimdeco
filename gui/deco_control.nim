## deco_control: main program.
##
## Env (headless checks):
##   NIMVCL_SCREENSHOT=path.png   lay out, render one frame and exit
##   NIMVCL_SHOTFORM=write|raw|snap|client  (screenshot) shoot that dialog,
##                                the snapshot summary view, or the main window
##                                with a made-up client_list (never the stored
##                                credentials), instead
##   NIMVCL_SORTCOL=<n>           (snap shot) sort by that column, like a
##                                header click; NIMVCL_SORTDESC=1 reverses it
##   NIMVCL_DARK=1                dark theme
##
## Flags:
##   --smoke                      show the form, paint one frame, exit
##   --selftest                   headless live check: connect with the stored
##                                credentials (loadCredentials) and read
##                                system_info; exits 0 on success
##   --selftest-snapshot          headless live check of the worker thread:
##                                connect, sweep every domain on the worker,
##                                pump the UI loop until the summary arrives
import std/[os, json, times, monotimes, strutils]
import nimvcl/prelude
import nimvcl/platform/sdlutil
import nimvcl/controls/listview
import nimdeco/client
# nimrad: imports begin
{.push warning[UnusedImport]: off.}
import unit1
import unit2
import unit3
{.pop.}
# nimrad: imports end
import deco_session
import snapshot_worker
import writes
# nimrad: fonts begin
# nimrad: fonts end

const
  appTitle {.strdefine.} = ""            # Project > Options: Application title
  appVersion {.strdefine, used.} = ""    # Project > Options: Version

proc selftest() =
  ## Headless live check against the real router: one login, one read.
  let creds = loadCredentials()
  let c = newDecoClient(creds)
  c.connect()
  let info = c.get("system_info")
  echo "selftest OK — system_info: ", $info
  c.close()

var
  snapFinished = false
  snapSummary: SnapshotSummary

proc selftestReport(s: SnapshotSummary) {.nimcall.} =
  ## UI thread, posted by the worker through runOnUi.
  snapFinished = true
  snapSummary = s

proc selftestSnapshot() =
  ## Headless live check of the worker thread: connect, start the sweep on the
  ## worker, pump the UI loop until the summary arrives.
  Application.init()
  let creds = loadCredentials()
  connectSession(creds.host, creds.email, creds.password,
                 creds.hostKeySha256, creds.port)
  let started = getMonoTime()
  if not startSnapshot(selftestReport):
    quit "worker did not start"
  var ticks = 0
  while not snapFinished:
    Application.processMessages()   # the UI thread keeps pumping while the worker reads
    inc ticks
    sleep(10)
  let ms = inMilliseconds(getMonoTime() - started)
  var errs = 0
  for row in snapSummary.rows:
    if row.status != "ok": inc errs
  echo "selftest-snapshot OK — ", snapSummary.ok, "/", snapSummary.total,
       " domains OK, ", errs, " errors (", ms, " ms; UI loop pumped ", ticks,
       " times while the worker ran)"
  for row in snapSummary.rows:
    if row.status != "ok":
      echo "  ", row.name, ": ", row.status
  closeSession()
  Application.shutdown()

proc shotSummary(mainForm: DecoMainForm) =
  ## A made-up sweep summary, for the screenshot (no connection needed).
  var s = SnapshotSummary(total: 4, ok: 3)
  s.rows = @[
    SnapshotRow(name: "system_info", category: "system", status: "ok", entries: 3),
    SnapshotRow(name: "client_list", category: "clients", status: "ok", entries: 128),
    SnapshotRow(name: "device_list", category: "devices", status: "ok", entries: 6),
    SnapshotRow(name: "usb_devices", category: "usb",
                status: "business error 12 (opcode 0x4381)", entries: 0)]
  mainForm.renderSnapshot(s)
  # NIMVCL_SORTCOL=<n> [+ NIMVCL_SORTDESC=1]: what a header click does
  let colTxt = getEnv("NIMVCL_SORTCOL")
  if colTxt.len > 0:
    var col = -1
    try: col = parseInt(colTxt)
    except ValueError: col = -1
    if col >= 0:
      let order = if getEnv("NIMVCL_SORTDESC") == "1": soDescending else: soAscending
      mainForm.sortItemsBy(col, order)

proc main() =
  if "--selftest" in commandLineParams():
    selftest()
    quit(0)
  if "--selftest-snapshot" in commandLineParams():
    selftestSnapshot()
    quit(0)
  let shot = getEnv("NIMVCL_SCREENSHOT")
  Application.init()
  if getEnv("NIMVCL_DARK") == "1":
    Application.theme = themeDark()
  # nimrad: forms begin
  let mainForm = newDecoMainForm()
  # nimrad: forms end
  when appTitle.len > 0:
    mainForm.caption = appTitle
  if shot.len > 0:
    mainForm.show()
    let shotForm = getEnv("NIMVCL_SHOTFORM")
    if shotForm == "write":
      let d = newDecoWriteForm()
      d.show()
      if not d.screenshot(shot):
        quit "screenshot failed: " & sdlError()
    elif shotForm == "raw":
      let d = newDecoRawForm()
      d.show()
      if not d.screenshot(shot):
        quit "screenshot failed: " & sdlError()
    elif shotForm == "snap":
      shotSummary(mainForm)
      if not mainForm.screenshot(shot):
        quit "screenshot failed: " & sdlError()
    elif shotForm == "client":
      # the README shot: made-up credentials and a made-up client_list
      mainForm.demoFill()
      if not mainForm.screenshot(shot):
        quit "screenshot failed: " & sdlError()
    else:
      if not mainForm.screenshot(shot):
        quit "screenshot failed: " & sdlError()
    echo "wrote ", shot
    Application.shutdown()
  elif "--smoke" in commandLineParams():
    # Hidden flag: show the form, paint one frame and exit (used by tests).
    mainForm.show()
    Application.processMessages()
    Application.shutdown()
  else:
    Application.run(mainForm)

main()