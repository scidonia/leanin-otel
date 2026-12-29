import OtelTest.Foundation
import Otel
import Otel.Install
import Otel.Export.Transport
import Otel.Export.OtlpHttpBackend
import Otel.Testing
import Std.Async.TCP
import Std.Net.Addr

namespace OtelTest.Collector

/-- One HTTP/1.1 request recorded by the loopback collector fixture. -/
structure CapturedRequest where
  method : String
  path : String
  head : String
  body : String
  deriving Repr, BEq, Inhabited

/-- A loopback HTTP/1.1 collector bound to an ephemeral `127.0.0.1` port. -/
structure Collector where
  port : UInt16
  requests : IO.Ref (List CapturedRequest)
  stop : IO Unit

private def awaitTask {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def sockAddr (port : UInt16) : Std.Net.SocketAddress :=
  .v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port := port }

private partial def findHeaderEnd (data : ByteArray) (i : Nat) : Option Nat :=
  if i + 4 > data.size then none
  else if data.get! i == 13 && data.get! (i + 1) == 10 &&
      data.get! (i + 2) == 13 && data.get! (i + 3) == 10 then
    some (i + 4)
  else findHeaderEnd data (i + 1)

private def parseContentLength (head : String) : Option Nat :=
  match (head.splitOn "\r\n").find? (fun line => line.startsWith "Content-Length:") with
  | none => none
  | some line =>
      match line.splitOn ":" with
      | [_, raw] => (raw.trimAscii.toString).toNat?
      | _ => none

private partial def readRequest (client : Std.Async.TCP.Socket.Client) (buf : ByteArray) :
    IO (String × String) := do
  match findHeaderEnd buf 0 with
  | none =>
      match ← Std.Async.Async.block (Std.Async.TCP.Socket.Client.recv? client 4096) with
      | some chunk => readRequest client (buf ++ chunk)
      | none => throw (IO.userError "connection closed before request headers")
  | some headerEnd =>
      let headBytes := buf.extract 0 headerEnd
      let head ←
        match String.fromUTF8? headBytes with
        | some s => pure s
        | none => throw (IO.userError "request headers are not valid UTF-8")
      let need := (parseContentLength head).getD 0
      if buf.size >= headerEnd + need then
        let bodyBytes := buf.extract headerEnd (headerEnd + need)
        let body ←
          match String.fromUTF8? bodyBytes with
          | some s => pure s
          | none => throw (IO.userError "request body is not valid UTF-8")
        pure (head, body)
      else
        match ← Std.Async.Async.block (Std.Async.TCP.Socket.Client.recv? client 4096) with
        | some chunk => readRequest client (buf ++ chunk)
        | none => throw (IO.userError "connection closed before request body")

/-- Start the collector, bind loopback port `0`, and launch the accept loop. -/
def Collector.start (maxRequests : Nat := 64) : IO Collector := do
  let server ← Std.Async.TCP.Socket.Server.mk
  Std.Async.TCP.Socket.Server.bind server (sockAddr 0)
  Std.Async.TCP.Socket.Server.listen server 16
  let addr ← Std.Async.TCP.Socket.Server.getSockName server
  let requests ← IO.mkRef ([] : List CapturedRequest)
  let stopFlag ← IO.mkRef false
  let task ← IO.asTask do
    let mut handled := 0
    while handled < maxRequests && !(← stopFlag.get) do
      match ← Std.Async.TCP.Socket.Server.tryAccept server with
      | none => IO.sleep 1
      | some client =>
          let (head, body) ← readRequest client ByteArray.empty
          let firstLine := (head.splitOn "\r\n").headD ""
          match firstLine.splitOn " " with
          | method :: target :: _ =>
              if method.isEmpty || target.isEmpty then
                throw (IO.userError "malformed HTTP request line")
              requests.modify
                (· ++ [{ method := method, path := target, head := head, body := body }])
              let raw := "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
              Std.Async.Async.block (Std.Async.TCP.Socket.Client.send client raw.toUTF8)
              Std.Async.Async.block (Std.Async.TCP.Socket.Client.shutdown client)
              handled := handled + 1
          | _ => throw (IO.userError "malformed HTTP request line")
  let stop : IO Unit := do
    stopFlag.set true
    let _ ← awaitTask task 3000
    pure ()
  pure { port := addr.port, requests := requests, stop := stop }

/-- Poll until at least `count` requests are captured or `timeoutMs` elapses. -/
def Collector.awaitRequests (c : Collector) (count : Nat) (timeoutMs : Nat := 3000) :
    IO (List CapturedRequest) := do
  let mut waited := 0
  let mut reqs ← c.requests.get
  while reqs.length < count && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
    reqs ← c.requests.get
  pure reqs

end OtelTest.Collector

namespace OtelTest

open Otel Otel.Install Otel.Export.Transport

private abbrev HttpReq := Otel.Export.Transport.HttpRequest

private def fixedTraceId : TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def fixedSpanId : SpanId := ⟨0x1112131415161718⟩

private def awaitTask {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def runBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let t ← IO.asTask act
  match ← awaitTask t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def insertSorted (s : String) : List String → List String
  | [] => [s]
  | x :: rest =>
      if (compare s x) != .gt then s :: x :: rest
      else x :: insertSorted s rest

private def sortStrings (xs : List String) : List String :=
  xs.foldl (fun acc s => insertSorted s acc) []

private def hasLine (head line : String) : Bool :=
  (head.splitOn "\r\n").any (fun l => l == line)

private def headerValue? (head name : String) : Option String :=
  let lower := name.toLower
  let lines := head.splitOn "\r\n"
  match lines with
  | [] => none
  | _ :: headerLines =>
      let found := headerLines.findSome? fun line =>
        if line.isEmpty then none
        else
          match line.splitOn ":" with
          | key :: rest =>
              if key.toLower == lower && !rest.isEmpty then
                some (String.intercalate ":" rest).trimAscii.toString
              else none
          | [] => none
      found

private def errText (e : Otel.ExportError) : String :=
  s!"{e.operation}: {e.message} ({e.details})"

private def checkCol0 (h : Harness) : IO Unit := do
  let c ← OtelTest.Collector.Collector.start
  try
    check h "COL0 collector start returns a nonzero loopback port" (c.port.toNat > 0)
    let probeBody := "{\"probe\":true}"
    let probeReq : HttpReq := {
      method := "POST"
      url := s!"http://127.0.0.1:{c.port.toNat}/fixture/probe"
      headers := [("Content-Type", "application/json")]
      body := probeBody
      timeoutMs := 2000 }
    match ← Otel.Export.Transport.defaultTransport.send probeReq with
    | Except.ok resp =>
        check h "COL0 fixture responds 200 with {} and Connection close"
          (resp.status == 200 && resp.body == "{}" &&
            resp.headers.any (fun h => h == ("Content-Length", "2")) &&
            resp.headers.any (fun h => h == ("Connection", "close")))
    | Except.error e =>
        check h "COL0 fixture responds 200 with {} and Connection close" false (errText e)
    let awaited ← runBounded (c.awaitRequests 1 3000) 4000
    let reqs := match awaited with
      | some rs => rs
      | none => []
    check h "COL0 bounded await captures exactly one probe request"
      (awaited.isSome && reqs.length == 1)
      s!"awaited settled: {awaited.isSome}, captured: {reqs.length}"
    let req? := reqs[0]?
    check h "COL0 recorded method is POST"
      (req?.map (·.method) == some "POST")
      s!"got {reprStr (req?.map (·.method))}"
    check h "COL0 recorded path is exact request target"
      (req?.map (·.path) == some "/fixture/probe")
      s!"got {reprStr (req?.map (·.path))}"
    check h "COL0 recorded head is a semantic HTTP/1.1 POST request head"
      (match req? with
       | some req =>
           (req.head.splitOn "\r\n").headD "" == "POST /fixture/probe HTTP/1.1" &&
             req.head.endsWith "\r\n\r\n" &&
             headerValue? req.head "Host" == some s!"127.0.0.1:{c.port.toNat}" &&
             headerValue? req.head "Content-Type" == some "application/json" &&
             headerValue? req.head "Content-Length" ==
               some s!"{probeBody.toUTF8.size}"
       | none => false)
      s!"got {reprStr (req?.map (·.head))}"
    check h "COL0 recorded body matches sent UTF-8 body"
      (req?.map (·.body) == some probeBody)
      s!"got {reprStr (req?.map (·.body))}"
    let stopped ← runBounded c.stop 3000
    check h "COL0 fixture stop completes bounded" (stopped.isSome)
  finally
    let _ ← runBounded c.stop 3000

private def checkCol1 (h : Harness) : IO Unit := do
  let c ← OtelTest.Collector.Collector.start
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let co1Env : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"http://127.0.0.1:{c.port.toNat}")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse co1Env
    let failures ← IO.mkRef ([] : List ExportFailure)
    let warns ← IO.mkRef ([] : List String)
    let manualClock ← Otel.Testing.ManualClock.new 1700000000000000000 0
    let opts : Options :=
      { clock := manualClock.clock
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend]
        errorReporter := fun failure => failures.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun message => warns.modify (· ++ [message]) }
    let bundle ← Otel.Install.installFromParseResult parsed opts
    bundles.modify (· ++ [bundle])
    checkEq h "CO1 parse warnings empty" parsed.warnings ([] : List Warning)
    check h "CO1 active signals all three"
      (bundle.activeSignals == [Signal.traces, Signal.logs, Signal.metrics] &&
        bundle.isInert == false &&
        bundle.warnings == ([] : List InstallWarning))
    checkEq h "CO1 no install warnings emitted" (← warns.get) ([] : List String)

    let span ← bundle.tracer.startSpan "co1-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "co1-log")
    let counter ← bundle.meter.counter "co1-counter" {}
    counter.addInt 2

    let drained ← runBounded bundle.shutdown 5000
    check h "CO1 shutdown completes bounded" (drained.isSome)
    let awaited ← runBounded (c.awaitRequests 3 5000) 5000
    let reqs := match awaited with
      | some rs => rs
      | none => []
    check h "CO1 collector received exactly three requests"
      (awaited.isSome && reqs.length == 3)
      s!"awaited settled: {awaited.isSome}, captured: {reqs.length}"
    check h "CO1 every request method is POST"
      (reqs.all (fun req => req.method == "POST"))
    checkEq h "CO1 request paths are exactly traces logs metrics"
      (sortStrings (reqs.map (·.path)))
      ["/v1/logs", "/v1/metrics", "/v1/traces"]
    check h "CO1 request heads use HTTP/1.1 loopback Host and JSON content type"
      (reqs.all fun req =>
        req.head.startsWith s!"POST {req.path} HTTP/1.1\r\n" &&
          hasLine req.head s!"Host: 127.0.0.1:{c.port.toNat}" &&
          hasLine req.head "Content-Type: application/json" &&
          hasLine req.head s!"Content-Length: {req.body.toUTF8.size}" &&
          hasLine req.head "Connection: close" &&
          req.head.endsWith "\r\n\r\n")
    check h "CO1 request bodies are nonempty"
      (reqs.all (fun req => req.body.toUTF8.size > 0))
    checkEq h "CO1 shutdown reports no export failures" (← failures.get)
      ([] : List ExportFailure)
    let shut2 ← runBounded bundle.shutdown 5000
    check h "CO1 repeated shutdown completes bounded" (shut2.isSome)
    let after1 ← c.requests.get
    check h "CO1 repeated shutdown sends no additional requests"
      (after1.length == 3 &&
        sortStrings (after1.map (·.path)) == ["/v1/logs", "/v1/metrics", "/v1/traces"])
      s!"after repeated shutdown captured {after1.length} requests at {reprStr (sortStrings (after1.map (·.path)))}"
    let flushedAfter ← runBounded bundle.flush 5000
    check h "CO1 flush after shutdown completes bounded" (flushedAfter.isSome)
    let after2 ← c.requests.get
    check h "CO1 flush after shutdown sends no additional requests"
      (after2.length == 3 &&
        sortStrings (after2.map (·.path)) == ["/v1/logs", "/v1/metrics", "/v1/traces"])
      s!"after post-shutdown flush captured {after2.length} requests at {reprStr (sortStrings (after2.map (·.path)))}"
  finally
    let bs ← bundles.get
    for b in bs do
      let _ ← runBounded b.shutdown 5000
    let _ ← runBounded c.stop 3000

def checkCollector (h : Harness) : IO Unit := do
  checkCol0 h
  checkCol1 h

end OtelTest
