## deco_control: main program.
##
## Env (headless checks):
##   NIMVCL_SCREENSHOT=path.png   lay out, render one frame and exit
##   NIMVCL_SHOTFORM=write|raw    (screenshot) shoot that dialog instead
##   NIMVCL_DARK=1                dark theme
##
## Flags:
##   --smoke                      show the form, paint one frame, exit
##   --selftest                   headless live check: connect with the stored
##                                credentials (loadCredentials) and read
##                                system_info; exits 0 on success
import std/[os, json]
import nimvcl/prelude
import nimvcl/platform/sdlutil
import nimdeco/client
# nimrad: imports begin
{.push warning[UnusedImport]: off.}
import unit1
import unit2
import unit3
{.pop.}
# nimrad: imports end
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

proc main() =
  if "--selftest" in commandLineParams():
    selftest()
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