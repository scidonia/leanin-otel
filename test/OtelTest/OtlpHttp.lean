import OtelTest.Foundation
import Otel
import Otel.Export
import Otel.Export.Transport
import Otel.Export.OtlpHttp
import Std.Async.TCP
import Std.Net.Addr

namespace OtelTest

private abbrev HttpReq := Otel.Export.Transport.HttpRequest
private abbrev HttpResp := Otel.Export.Transport.HttpResponse
private abbrev Tr := Otel.Export.Transport.Transport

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

private def errText (e : Otel.ExportError) : String :=
  s!"{e.operation}: {e.message} ({e.details})"

private def recordingTransport (ref : IO.Ref (List HttpReq))
    (reply : HttpReq → IO (Except Otel.ExportError HttpResp)) : Tr :=
  { name := "fake"
    send := fun req => do
      ref.modify (· ++ [req])
      reply req }

private def sockAddr (port : UInt16) : Std.Net.SocketAddress :=
  .v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port := port }

private def startServer : IO (Std.Async.TCP.Socket.Server × UInt16) := do
  let server ← Std.Async.TCP.Socket.Server.mk
  Std.Async.TCP.Socket.Server.bind server (sockAddr 0)
  Std.Async.TCP.Socket.Server.listen server 4
  let addr ← Std.Async.TCP.Socket.Server.getSockName server
  pure (server, addr.port)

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
    IO (ByteArray × String) := do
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
        pure (headBytes, body)
      else
        match ← Std.Async.Async.block (Std.Async.TCP.Socket.Client.recv? client 4096) with
        | some chunk => readRequest client (buf ++ chunk)
        | none => throw (IO.userError "connection closed before request body")

private def httpResponse (statusLine body : String) : String :=
  s!"{statusLine}\r\nContent-Length: {body.toUTF8.size}\r\nConnection: close\r\n\r\n{body}"

private def checkPh1 (h : Harness) : IO Unit := do
  let urls := [
    ("https://example.com/v1/traces", "unsupported scheme", "http://"),
    ("http://", "malformed URL", ""),
    ("not-a-url", "malformed URL", ""),
    ("http://example.invalid/v1/traces", "unsupported host", "only IPv4 literals and localhost are supported"),
    ("http://127.0.0.1:70000/", "port out of range", ""),
    ("http://user@127.0.0.1/", "userinfo is not supported", "")
  ]
  for (url, kind, detail) in urls do
    let result ← Otel.Export.Transport.defaultTransport.send { url := url, timeoutMs := 1000 }
    match result with
    | Except.ok _ =>
        check h s!"PH1 rejects {url}" false "expected a transport error"
    | Except.error e =>
        checkEq h s!"PH1 {url} operation is transport" e.operation "transport"
        checkEq h s!"PH1 {url} has no status" e.status (none : Option Nat)
        check h s!"PH1 {url} message names failure kind"
          (e.message.contains kind) s!"message was '{e.message}'"
        if !detail.isEmpty then
          check h s!"PH1 {url} details state the limitation"
            (e.details.contains detail) s!"details was '{e.details}'"

private def checkPh2 (h : Harness) : IO Unit := do
  let (server, port) ← startServer
  let stop ← IO.mkRef false
  let requests ← IO.mkRef ([] : List (String × String))
  let serverTask ← IO.asTask do
    let mut handled := 0
    while handled < 2 && !(← stop.get) do
      match ← Std.Async.TCP.Socket.Server.tryAccept server with
      | none => IO.sleep 1
      | some client =>
          let (headBytes, body) ← readRequest client ByteArray.empty
          let head ←
            match String.fromUTF8? headBytes with
            | some s => pure s
            | none => throw (IO.userError "request headers are not valid UTF-8")
          requests.modify (· ++ [(head, body)])
          let raw :=
            if handled == 0 then
              httpResponse "HTTP/1.1 200 OK" "{\"ok\":true}"
            else
              httpResponse "HTTP/1.1 503 Service Unavailable" "busy"
          Std.Async.Async.block (Std.Async.TCP.Socket.Client.send client raw.toUTF8)
          Std.Async.Async.block (Std.Async.TCP.Socket.Client.shutdown client)
          handled := handled + 1
  try
    let firstReq : HttpReq := {
      method := "POST"
      url := s!"http://127.0.0.1:{port.toNat}/v1/traces?x=1"
      headers := [("X-Trace", "abc"), ("Content-Type", "application/text"), ("X-Second", "two")]
      body := "{\"a\":1}"
      timeoutMs := 2000 }
    let firstResult ← Otel.Export.Transport.defaultTransport.send firstReq
    let secondReq : HttpReq := {
      method := "POST"
      url := s!"http://localhost:{port.toNat}/v1/logs"
      body := ""
      timeoutMs := 2000 }
    let secondResult ← Otel.Export.Transport.defaultTransport.send secondReq
    match firstResult with
    | Except.error e =>
        check h "PH2 first loopback exchange returns a response" false (errText e)
    | Except.ok resp =>
        checkEq h "PH2 first response status" resp.status 200
        checkEq h "PH2 first response body" resp.body "{\"ok\":true}"
    match secondResult with
    | Except.error e =>
        check h "PH2 second loopback exchange returns a response" false (errText e)
    | Except.ok resp =>
        checkEq h "PH2 second response status is 503" resp.status 503
        checkEq h "PH2 second response body" resp.body "busy"
    let reqs ← requests.get
    checkEq h "PH2 server received both requests" reqs.length 2
    match reqs with
    | [(head1, body1), (head2, body2)] =>
        let expectedHead1 :=
          s!"POST /v1/traces?x=1 HTTP/1.1\r\n" ++
          s!"Host: 127.0.0.1:{port.toNat}\r\n" ++
          "Content-Type: application/text\r\n" ++
          "Content-Length: 7\r\n" ++
          "Connection: close\r\n" ++
          "X-Trace: abc\r\n" ++
          "X-Second: two\r\n" ++
          "\r\n"
        checkEq h "PH2 first request head is exact HTTP/1.1" head1 expectedHead1
        checkEq h "PH2 first request body bytes match Content-Length" body1 "{\"a\":1}"
        let expectedHead2 :=
          s!"POST /v1/logs HTTP/1.1\r\n" ++
          s!"Host: localhost:{port.toNat}\r\n" ++
          "Content-Type: application/json\r\n" ++
          "Content-Length: 0\r\n" ++
          "Connection: close\r\n" ++
          "\r\n"
        checkEq h "PH2 localhost request head uses default Content-Type" head2 expectedHead2
        checkEq h "PH2 localhost request body is empty" body2 ""
    | _ => pure ()
  finally
    stop.set true
    let _ ← awaitTask serverTask 3000

private def checkPh3 (h : Harness) : IO Unit := do
  -- (a) a server that accepts and reads the request but never responds.
  let (stallServer, stallPort) ← startServer
  let stallStop ← IO.mkRef false
  let release ← IO.Promise.new
  let stallSeen ← IO.mkRef false
  let stallTask ← IO.asTask do
    let mut done := false
    while !done && !(← stallStop.get) do
      match ← Std.Async.TCP.Socket.Server.tryAccept stallServer with
      | none => IO.sleep 1
      | some client =>
          let _ ← readRequest client ByteArray.empty
          stallSeen.set true
          let _ ← IO.wait release.result?
          Std.Async.Async.block (Std.Async.TCP.Socket.Client.shutdown client)
          done := true
  try
    let req : HttpReq := {
      url := s!"http://127.0.0.1:{stallPort.toNat}/v1/traces"
      body := "{}"
      timeoutMs := 150 }
    let result ← runBounded (Otel.Export.Transport.defaultTransport.send req) 3000
    check h "PH3 timeout call returns within bounded wait" result.isSome
    match result with
    | none => pure ()
    | some (Except.ok _) =>
        check h "PH3 stalled server yields timeout error" false "got a response"
    | some (Except.error e) =>
        checkEq h "PH3 timeout operation is transport" e.operation "transport"
        checkEq h "PH3 timeout has no status" e.status (none : Option Nat)
        check h "PH3 timeout message names timed out"
          (e.message.contains "timed out") s!"message was '{e.message}'"
    check h "PH3 stall server reached the request" (← stallSeen.get)
  finally
    release.resolve ()
    stallStop.set true
    let _ ← awaitTask stallTask 3000
  -- (b) a server that accepts, reads the request, and closes without a response.
  let (closeServer, closePort) ← startServer
  let closeStop ← IO.mkRef false
  let closeSeen ← IO.mkRef false
  let closeTask ← IO.asTask do
    let mut done := false
    while !done && !(← closeStop.get) do
      match ← Std.Async.TCP.Socket.Server.tryAccept closeServer with
      | none => IO.sleep 1
      | some client =>
          let _ ← readRequest client ByteArray.empty
          closeSeen.set true
          Std.Async.Async.block (Std.Async.TCP.Socket.Client.shutdown client)
          done := true
  try
    let req : HttpReq := {
      url := s!"http://127.0.0.1:{closePort.toNat}/v1/traces"
      body := "{}"
      timeoutMs := 2000 }
    let result ← runBounded (Otel.Export.Transport.defaultTransport.send req) 3000
    check h "PH3 read-failure call returns within bounded wait" result.isSome
    match result with
    | none => pure ()
    | some (Except.ok _) =>
        check h "PH3 closed connection yields transport error" false "got a response"
    | some (Except.error e) =>
        checkEq h "PH3 close operation is transport" e.operation "transport"
        checkEq h "PH3 close has no status" e.status (none : Option Nat)
        check h "PH3 close message/details name the connection failure"
          (e.message.contains "connection" || e.details.contains "connection" ||
            e.details.contains "closed")
          s!"message '{e.message}', details '{e.details}'"
    check h "PH3 close server reached the request" (← closeSeen.get)
  finally
    closeStop.set true
    let _ ← awaitTask closeTask 3000

private def mkSignalConfig (endpoint : String) (headers : List (String × String))
    (timeoutMs : Nat) : Otel.SignalConfig :=
  { enabled := true
    endpoint := some endpoint
    protocol := .httpJson
    headers := headers
    timeoutMs := timeoutMs }

private def mkConfig (traces logs metrics : Otel.SignalConfig) : Otel.Config :=
  { traces := traces, logs := logs, metrics := metrics }

private def ph4Headers : List (String × String) := [("X-Sig", "no-ct")]

private def ph4CtHeaders : List (String × String) :=
  [ ("Content-Type", "application/text")
  , ("X-A", "1")
  , ("content-type", "text/plain")
  , ("X-B", "2") ]

private def ph4CtExpected : List (String × String) :=
  [ ("Content-Type", "application/text")
  , ("X-A", "1")
  , ("X-B", "2") ]

private def phSpan : Otel.SpanData :=
  { ctx := { traceId := ⟨1, 2⟩, spanId := ⟨3⟩ }
    name := "ph-span"
    startUnixNano := 10
    endUnixNano := 20 }

private def phLog : Otel.LogRecord :=
  { timeUnixNano := 30
    observedTimeUnixNano := 31
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.string "ph-log" }

private def phMetric : Otel.MetricData :=
  .sum { name := "ph-metric"
         points := [{ timeUnixNano := 40, value := .int 5 }] }

private def checkPh4Signal {α : Type} (h : Harness) (signal expectedUrl : String)
    (expectedTimeout : Nat) (encode : List α → String)
    (mkSigConfig : List (String × String) → Otel.Config)
    (build : Otel.Config → Tr → Except Otel.ExportError (Otel.Exporter α))
    (records : List α) (emptyPayload : String) : IO Unit := do
  let requests ← IO.mkRef ([] : List HttpReq)
  let transport := recordingTransport requests (fun _ => pure (Except.ok { status := 200 }))
  match build (mkSigConfig ph4Headers) transport with
  | Except.error e =>
      check h s!"PH4 {signal} constructs with valid config" false (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.error e =>
          check h s!"PH4 {signal} nonempty export succeeds" false (errText e)
      | Except.ok () =>
          let reqs ← requests.get
          checkEq h s!"PH4 {signal} nonempty batch sends one request" reqs.length 1
          match reqs with
          | [req] =>
              checkEq h s!"PH4 {signal} method is POST" req.method "POST"
              checkEq h s!"PH4 {signal} url is the configured endpoint" req.url expectedUrl
              checkEq h s!"PH4 {signal} body matches OTLP encoder" req.body (encode records)
              checkEq h s!"PH4 {signal} timeout matches signal config"
                req.timeoutMs expectedTimeout
              checkEq h s!"PH4 {signal} default Content-Type precedes configured headers"
                req.headers (("Content-Type", "application/json") :: ph4Headers)
          | _ => pure ()
          requests.set []
          match ← exporter.export [] with
          | Except.error e =>
              check h s!"PH4 {signal} empty batch export succeeds" false (errText e)
          | Except.ok () =>
              let emptyReqs ← requests.get
              checkEq h s!"PH4 {signal} empty batch sends one request" emptyReqs.length 1
              match emptyReqs with
              | [req] =>
                  checkEq h s!"PH4 {signal} empty batch sends empty payload"
                    req.body emptyPayload
                  checkEq h s!"PH4 {signal} empty batch timeout unchanged"
                    req.timeoutMs expectedTimeout
                  checkEq h s!"PH4 {signal} empty batch headers unchanged"
                    req.headers (("Content-Type", "application/json") :: ph4Headers)
              | _ => pure ()
  let ctRequests ← IO.mkRef ([] : List HttpReq)
  let ctTransport := recordingTransport ctRequests
    (fun _ => pure (Except.ok { status := 200 }))
  match build (mkSigConfig ph4CtHeaders) ctTransport with
  | Except.error e =>
      check h s!"PH4 {signal} constructs with configured Content-Type" false (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.error e =>
          check h s!"PH4 {signal} configured Content-Type export succeeds" false (errText e)
      | Except.ok () =>
          let reqs ← ctRequests.get
          checkEq h s!"PH4 {signal} configured Content-Type sends one request" reqs.length 1
          match reqs with
          | [req] =>
              checkEq h s!"PH4 {signal} configured Content-Type is kept once in order"
                req.headers ph4CtExpected
          | _ => pure ()

private def checkPh4 (h : Harness) : IO Unit := do
  let tracesEndpoint := "http://collector:4318/v1/traces"
  let logsEndpoint := "http://collector:4318/custom/logs"
  let metricsEndpoint := "http://collector:4318/v1/metrics"
  let tracesTimeout := 1111
  let logsTimeout := 2222
  let metricsTimeout := 3333
  let mkTraces headers := mkConfig
    (mkSignalConfig tracesEndpoint headers tracesTimeout)
    (mkSignalConfig logsEndpoint [("X-Sig", "logs")] logsTimeout)
    (mkSignalConfig metricsEndpoint [("X-Sig", "metrics")] metricsTimeout)
  let mkLogs headers := mkConfig
    (mkSignalConfig tracesEndpoint [("X-Sig", "traces")] tracesTimeout)
    (mkSignalConfig logsEndpoint headers logsTimeout)
    (mkSignalConfig metricsEndpoint [("X-Sig", "metrics")] metricsTimeout)
  let mkMetrics headers := mkConfig
    (mkSignalConfig tracesEndpoint [("X-Sig", "traces")] tracesTimeout)
    (mkSignalConfig logsEndpoint [("X-Sig", "logs")] logsTimeout)
    (mkSignalConfig metricsEndpoint headers metricsTimeout)
  checkPh4Signal h "traces" tracesEndpoint tracesTimeout Otel.Otlp.encodeTraces mkTraces
    (fun cfg transport => Otel.Export.OtlpHttp.tracesExporter cfg transport)
    [phSpan] "{\"resourceSpans\":[]}"
  checkPh4Signal h "logs" logsEndpoint logsTimeout Otel.Otlp.encodeLogs mkLogs
    (fun cfg transport => Otel.Export.OtlpHttp.logsExporter cfg transport)
    [phLog] "{\"resourceLogs\":[]}"
  checkPh4Signal h "metrics" metricsEndpoint metricsTimeout Otel.Otlp.encodeMetrics mkMetrics
    (fun cfg transport => Otel.Export.OtlpHttp.metricsExporter cfg transport)
    [phMetric] "{\"resourceMetrics\":[]}"

private def checkPh5Signal {α : Type} (h : Harness) (signal : String)
    (config : Otel.Config)
    (build : Otel.Config → Tr → Except Otel.ExportError (Otel.Exporter α))
    (records : List α) : IO Unit := do
  let runWith (reply : HttpReq → IO (Except Otel.ExportError HttpResp)) :
      IO (Except Otel.ExportError Unit) := do
    let requests ← IO.mkRef ([] : List HttpReq)
    let transport := recordingTransport requests reply
    match build config transport with
    | Except.error e => pure (Except.error e)
    | Except.ok exporter => exporter.export records
  -- 2xx responses return ok.
  for status in [200, 204] do
    let res ← runWith fun _ => pure (Except.ok { status := status })
    match res with
    | Except.ok () => check h s!"PH5 {signal} {status} returns ok" true
    | Except.error e =>
        check h s!"PH5 {signal} {status} returns ok" false (errText e)
  -- Non-2xx responses carry status and body in a structured error.
  let res404 ← runWith fun _ =>
    pure (Except.ok { status := 404, body := "missing resource" })
  match res404 with
  | Except.ok () =>
      check h s!"PH5 {signal} 404 is an error" false "returned ok"
  | Except.error e =>
      checkEq h s!"PH5 {signal} 404 operation is export" e.operation "export"
      checkEq h s!"PH5 {signal} 404 status preserved" e.status (some 404)
      check h s!"PH5 {signal} 404 message names HTTP failure"
        (e.message.contains "HTTP" && e.message.contains "failed")
        s!"message was '{e.message}'"
      checkEq h s!"PH5 {signal} 404 details carry response body"
        e.details "missing resource"
  let body600 := String.ofList (List.replicate 600 'a')
  let body512 := String.ofList (List.replicate 512 'a')
  let res500 ← runWith fun _ =>
    pure (Except.ok { status := 500, body := body600 })
  match res500 with
  | Except.ok () =>
      check h s!"PH5 {signal} 500 is an error" false "returned ok"
  | Except.error e =>
      checkEq h s!"PH5 {signal} 500 operation is export" e.operation "export"
      checkEq h s!"PH5 {signal} 500 status preserved" e.status (some 500)
      check h s!"PH5 {signal} 500 message names HTTP failure"
        (e.message.contains "HTTP" && e.message.contains "failed")
        s!"message was '{e.message}'"
      checkEq h s!"PH5 {signal} 500 details are bounded to 512 bytes"
        e.details.length 512
      checkEq h s!"PH5 {signal} 500 details are the first 512 bytes"
        e.details body512
  -- Transport error is surfaced as an export error with original fields preserved.
  let resTransport ← runWith fun _ =>
    pure (Except.error
      { operation := "transport", message := "boom", details := "d", status := some 7 })
  match resTransport with
  | Except.ok () =>
      check h s!"PH5 {signal} transport error surfaces" false "returned ok"
  | Except.error e =>
      checkEq h s!"PH5 {signal} transport error operation becomes export" e.operation "export"
      checkEq h s!"PH5 {signal} transport error preserves message" e.message "boom"
      checkEq h s!"PH5 {signal} transport error preserves details" e.details "d"
      checkEq h s!"PH5 {signal} transport error preserves status" e.status (some 7)
  -- A throwing transport is converted to a structured error.
  let resThrow ← runWith fun _ => throw (IO.userError "wire down")
  match resThrow with
  | Except.ok () =>
      check h s!"PH5 {signal} thrown transport error surfaces" false "returned ok"
  | Except.error e =>
      checkEq h s!"PH5 {signal} thrown error operation is export" e.operation "export"
      checkEq h s!"PH5 {signal} thrown error has no status" e.status (none : Option Nat)
      check h s!"PH5 {signal} thrown error message names signal and transport"
        (e.message.contains signal && e.message.contains "transport")
        s!"message was '{e.message}'"
      check h s!"PH5 {signal} thrown error details include cause"
        (e.details.contains "wire down") s!"details was '{e.details}'"

private def checkPh5 (h : Harness) : IO Unit := do
  let config := mkConfig
    (mkSignalConfig "http://collector:4318/v1/traces" [] 10000)
    (mkSignalConfig "http://collector:4318/v1/logs" [] 10000)
    (mkSignalConfig "http://collector:4318/v1/metrics" [] 10000)
  checkPh5Signal h "traces" config
    (fun cfg transport => Otel.Export.OtlpHttp.tracesExporter cfg transport) [phSpan]
  checkPh5Signal h "logs" config
    (fun cfg transport => Otel.Export.OtlpHttp.logsExporter cfg transport) [phLog]
  checkPh5Signal h "metrics" config
    (fun cfg transport => Otel.Export.OtlpHttp.metricsExporter cfg transport) [phMetric]

private def checkPh6Signal {α : Type} (h : Harness) (signal : String)
    (mkFromSignal : Otel.SignalConfig → Otel.Config)
    (build : Otel.Config → Tr → Except Otel.ExportError (Otel.Exporter α)) : IO Unit := do
  let calls ← IO.mkRef (0 : Nat)
  let transport : Tr := {
    name := "never-called"
    send := fun _ => do
      calls.modify (· + 1)
      throw (IO.userError "transport was called during construction") }
  let expectRefusal (label reason : String) (sc : Otel.SignalConfig) : IO Unit := do
    match build (mkFromSignal sc) transport with
    | Except.ok _ =>
        check h s!"PH6 {signal} {label} is refused" false "construction returned Ok"
    | Except.error e =>
        checkEq h s!"PH6 {signal} {label} operation is configure" e.operation "configure"
        checkEq h s!"PH6 {signal} {label} has no status" e.status (none : Option Nat)
        checkEq h s!"PH6 {signal} {label} details are empty" e.details ""
        check h s!"PH6 {signal} {label} message names signal and reason"
          (e.message.contains signal && e.message.contains reason)
          s!"message was '{e.message}'"
  expectRefusal "disabled" "disabled"
    { enabled := false
      endpoint := some "http://127.0.0.1:1/v1/traces"
      protocol := .httpJson }
  expectRefusal "missing endpoint" "missing endpoint"
    { enabled := true
      endpoint := none
      protocol := .httpJson }
  expectRefusal "unsupported protocol" "unsupported protocol"
    { enabled := true
      endpoint := some "http://127.0.0.1:1/v1/traces"
      protocol := .unsupported "grpc" }
  checkEq h s!"PH6 {signal} construction never invokes transport" (← calls.get) 0

private def checkPh6 (h : Harness) : IO Unit := do
  checkPh6Signal h "traces" (fun sc => mkConfig sc {} {})
    (fun cfg transport => Otel.Export.OtlpHttp.tracesExporter cfg transport)
  checkPh6Signal h "logs" (fun sc => mkConfig {} sc {})
    (fun cfg transport => Otel.Export.OtlpHttp.logsExporter cfg transport)
  checkPh6Signal h "metrics" (fun sc => mkConfig {} {} sc)
    (fun cfg transport => Otel.Export.OtlpHttp.metricsExporter cfg transport)

def checkOtlpHttp (h : Harness) : IO Unit := do
  checkPh1 h
  checkPh2 h
  checkPh3 h
  checkPh4 h
  checkPh5 h
  checkPh6 h

end OtelTest
