## snapshot_worker: the full-domain sweep, off the UI thread.
##
## nimdeco's transport is synchronous and one `snapshot` is ~73 reads over a
## single login: ~25 s against a real Deco. Run on the UI thread that freezes
## the window for the whole sweep, so it runs in a worker thread and delivers
## its summary back through `runOnUi` (nimvcl's thread-safe way to reach the
## UI thread).
##
## The connection is not re-entrant: while a sweep is in flight the transport
## belongs to the worker. `snapshotRunning()` is true for that whole time and
## the forms defer their own reads until the summary arrives.

import std/[atomics, json]
import nimvcl/prelude            # runOnUi
import nimdeco/client
import deco_session

type
  SnapshotRow* = object
    name*: string
    category*: string
    status*: string   ## "ok", or the error text the domain answered
    entries*: int     ## rows the report view would show (0 = none)

  SnapshotSummary* = object
    ok*: int
    total*: int
    error*: string    ## "" unless the sweep itself failed
    rows*: seq[SnapshotRow]

  SnapshotDoneProc* = proc(s: SnapshotSummary) {.nimcall.}

var
  worker: Thread[void]
  threadStarted = false
  running: Atomic[bool]
  cancelFlag: Atomic[bool]
  onDone: SnapshotDoneProc

proc entryCount(doc: JsonNode): int =
  ## How many rows the report view would show for this domain: the first
  ## array-of-objects field, otherwise the number of top-level fields.
  if doc.kind != JObject:
    return 0
  for k, v in doc:
    if v.kind == JArray and v.len > 0 and v[0].kind == JObject:
      return v.len
  result = doc.len

proc sweep(): SnapshotSummary =
  ## One login, every read domain; a broken domain becomes an error row. Stops
  ## between domains when `stopSnapshot` asked it to.
  result.total = ReadOps.len
  for op in ReadOps:
    if cancelFlag.load():
      result.error = "cancelled"
      break
    var row = SnapshotRow(name: op.name, category: op.category, status: "ok")
    try:
      let doc = decoClient.t.call(op.code)
      row.entries = entryCount(doc)
      inc result.ok
    except CatchableError as e:
      row.status = e.msg
    result.rows.add row

proc snapshotThread() {.thread.} =
  # `decoClient` is the shared session global: the worker reads it while the
  # UI thread is told to leave the connection alone (see `snapshotRunning`).
  var summary: SnapshotSummary
  {.cast(gcsafe).}:
    try:
      summary = sweep()
    except CatchableError as e:
      summary.error = e.msg
    running.store(false)
    # hand the summary to the UI thread (the handler cannot capture anything)
    runOnUi(summary, onDone)

proc snapshotRunning*(): bool =
  running.load()

proc startSnapshot*(handler: SnapshotDoneProc): bool =
  ## Start a sweep in the worker thread. False when one is already running.
  ## `handler` (a top-level proc) runs on the UI thread with the summary.
  if running.load():
    return false
  # reap the previous worker (it exits right after posting its result)
  if threadStarted:
    joinThread(worker)
    threadStarted = false
  onDone = handler
  cancelFlag.store(false)
  running.store(true)
  createThread(worker, snapshotThread)
  threadStarted = true
  true

proc stopSnapshot*() =
  ## Ask a running sweep to stop and wait for the worker. Called on shutdown:
  ## the connection must not be closed while the worker still reads from it.
  if threadStarted:
    if running.load():
      cancelFlag.store(true)
    joinThread(worker)
    threadStarted = false