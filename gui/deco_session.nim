## deco_session: the live Deco session shared by the forms.
##
## This is the seam between the GUI and nimdeco. The forms never touch the
## transport directly; they go through here. `writes.nim` is the (refusing)
## write path — nimdeco is deliberately read-only, see ../coordination.md.
import nimdeco/client

var decoClient*: DecoClient = nil
## The connected client, or nil. Set by `connectSession`, cleared by
## `closeSession`.

proc sessionConnected*(): bool =
  decoClient != nil and decoClient.isConnected()

proc closeSession*() =
  if decoClient != nil:
    try:
      decoClient.close()
    except CatchableError:
      discard
    decoClient = nil

proc connectSession*(host, email, password, hostKeySha256: string,
                     port = 0) =
  ## Construct and connect (SSH + auth + ALLOC). Raises DecoError on any
  ## failure; the previous session, if any, is closed first.
  closeSession()
  let p = if port > 0: port else: defaultPort()
  decoClient = newDecoClient(host, email, password, hostKeySha256, p)
  decoClient.connect()

proc requireClient*(): DecoClient =
  ## The connected client, or a DecoError the forms can show.
  if not sessionConnected():
    raise newDecoError("not connected")
  decoClient
