import OtelTest.Foundation
import Otel
import Otel.Export
import Otel.Export.Transport
import Otel.Export.OtlpHttp
import Otel.Export.OtlpHttpBackend
import Otel.Install
import Otel.Testing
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
  match (head.splitOn "\r\n").find? (fun line =>
      line.toLower.startsWith "content-length:") with
  | none => none
  | some line =>
      match line.splitOn ":" with
      | _ :: rawParts =>
          (String.intercalate ":" rawParts).trimAscii.toString.toNat?
      | [] => none

private structure ParsedRequestHead where
  method : String
  target : String
  version : String
  headers : List (String × String)

private def parseRequestHead (head : String) : Option ParsedRequestHead :=
  match head.splitOn "\r\n" with
  | [] => none
  | requestLine :: rest =>
      match requestLine.splitOn " " with
      | [method, target, version] =>
          let headers := rest.filterMap fun line =>
            if line.isEmpty then none
            else
              match line.splitOn ":" with
              | name :: valueParts =>
                  if valueParts.isEmpty then none
                  else
                    some (name, (String.intercalate ":" valueParts).trimAscii.toString)
              | [] => none
          some { method := method, target := target, version := version, headers := headers }
      | _ => none

private def requestHeader? (parsed : ParsedRequestHead) (name : String) : Option String :=
  let lower := name.toLower
  (parsed.headers.find? (fun (k, _) => k.toLower == lower)).map Prod.snd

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
    ("ftp://127.0.0.1/", "unsupported scheme"),
    ("http://", "malformed URL"),
    ("http://127.0.0.1:70000/", "port"),
    ("http:///v1/traces", "malformed URL")
  ]
  for (url, kind) in urls do
    let result ← Otel.Export.Transport.defaultTransport.send { url := url, timeoutMs := 1000 }
    match result with
    | Except.ok _ =>
        check h s!"PH1 rejects {url}" false "expected a transport error"
    | Except.error e =>
        checkEq h s!"PH1 {url} operation is transport" e.operation "transport"
        checkEq h s!"PH1 {url} has no status" e.status (none : Option Nat)
        check h s!"PH1 {url} message names failure class '{kind}'"
          (e.message.contains kind) s!"message was '{e.message}'"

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
        match parseRequestHead head1, parseRequestHead head2 with
        | some parsed1, some parsed2 =>
            check h "PH2 first head is a well-formed HTTP/1.1 POST request line"
              (parsed1.method == "POST" && parsed1.target == "/v1/traces?x=1" &&
                parsed1.version == "HTTP/1.1" && head1.endsWith "\r\n\r\n")
            checkEq h "PH2 first request Host header"
              (requestHeader? parsed1 "Host") (some s!"127.0.0.1:{port.toNat}")
            checkEq h "PH2 first supplied Content-Type header"
              (requestHeader? parsed1 "Content-Type") (some "application/text")
            checkEq h "PH2 first Content-Length equals UTF-8 body byte count"
              (requestHeader? parsed1 "Content-Length") (some "7")
            checkEq h "PH2 first custom headers present case-insensitively"
              (requestHeader? parsed1 "x-trace", requestHeader? parsed1 "X-SECOND")
              (some "abc", some "two")
            checkEq h "PH2 first request body bytes match Content-Length" body1 "{\"a\":1}"
            check h "PH2 second head is a well-formed HTTP/1.1 POST request line"
              (parsed2.method == "POST" && parsed2.target == "/v1/logs" &&
                parsed2.version == "HTTP/1.1" && head2.endsWith "\r\n\r\n")
            checkEq h "PH2 second request Host header"
              (requestHeader? parsed2 "Host") (some s!"localhost:{port.toNat}")
            checkEq h "PH2 second Content-Length is zero for empty body"
              (requestHeader? parsed2 "Content-Length") (some "0")
            checkEq h "PH2 localhost request body is empty" body2 ""
        | _, _ =>
            check h "PH2 request heads parse into request line and headers" false
              s!"heads were '{head1}' and '{head2}'"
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

private def acceptedNonJson (p : Otel.Protocol) : Bool :=
  p != .httpJson &&
    (match p with
     | .unsupported _ => false
     | _ => true)

/-! Independent test-side protobuf wire decoder for the PC2/PC3 oracle. It never
calls production encoders or any production protobuf module. -/

namespace PcProtoOracle

private inductive PbValue where
  | varint (v : UInt64) (len : Nat)
  | fixed32 (bits : UInt32)
  | fixed64 (bits : UInt64)
  | bytes (bs : List UInt8)
  deriving BEq, Repr, Inhabited

private structure PbField where
  number : Nat
  wire : Nat
  value : PbValue
  deriving BEq, Repr, Inhabited

private inductive PbAny where
  | str (s : String)
  | boolean (b : Bool)
  | integer (i : Int)
  | doubleBits (bits : UInt64)
  | arr (xs : List PbAny)
  | kv (entries : List (String × PbAny))
  | rawBytes (bs : List UInt8)
  deriving BEq, Repr, Inhabited

private def pbReadVarint (data : Array UInt8) (idx : Nat) : Option (UInt64 × Nat) :=
  let rec go (i : Nat) (mul : UInt64) (acc : UInt64) (count : Nat) :
      Option (UInt64 × Nat) :=
    if count >= 10 then none
    else if i >= data.size then none
    else
      let b := data[i]!.toNat
      if count == 9 && b > 1 then none
      else
        let acc := acc ||| (UInt64.ofNat (b &&& 0x7f) * mul)
        if b < 0x80 then some (acc, i + 1)
        else go (i + 1) (mul * 128) acc (count + 1)
  go idx 1 0 0

private def pbReadLE (data : Array UInt8) (idx : Nat) (width : Nat) :
    Option (UInt64 × Nat) :=
  if idx + width > data.size then none
  else
    let rec go (j : Nat) (pow : UInt64) (acc : UInt64) : UInt64 :=
      if j >= width then acc
      else
        let byte := UInt64.ofNat data[idx + j]!.toNat
        go (j + 1) (pow * 256) (acc ||| byte * pow)
    some (go 0 1 0, idx + width)

private partial def pbDecodeAux (data : Array UInt8) (idx : Nat) (acc : List PbField) :
    Option (List PbField) :=
  if idx >= data.size then some acc.reverse
  else
    match pbReadVarint data idx with
    | none => none
    | some (tag, i1) =>
      let number := tag.toNat >>> 3
      let wire := tag.toNat &&& 7
      if number == 0 then none
      else
        match wire with
        | 0 =>
          match pbReadVarint data i1 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 0, value := .varint v (i2 - i1) } :: acc)
        | 1 =>
          match pbReadLE data i1 8 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 1, value := .fixed64 v } :: acc)
        | 2 =>
          match pbReadVarint data i1 with
          | none => none
          | some (len, i2) =>
            let n := len.toNat
            if i2 + n > data.size then none
            else
              let payload := data.extract i2 (i2 + n)
              pbDecodeAux data (i2 + n)
                ({ number := number, wire := 2, value := .bytes payload.toList } :: acc)
        | 5 =>
          match pbReadLE data i1 4 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 5, value := .fixed32 v.toUInt32 } :: acc)
        | _ => none

private def pbDecode (bytes : ByteArray) : Option (List PbField) :=
  pbDecodeAux bytes.data 0 []

private def pbDecodeList (bytes : List UInt8) : Option (List PbField) :=
  pbDecode (ByteArray.mk bytes.toArray)

private def pbFields (fs : List PbField) (number : Nat) : List PbField :=
  fs.filter (fun f => f.number == number)

private def pbSingleField? (fs : List PbField) (number : Nat) : Option PbField :=
  match pbFields fs number with
  | [f] => some f
  | _ => none

private def pbAllFieldNumbers (fs : List PbField) : List Nat :=
  fs.map (fun f => f.number)

private def pbHasField (fs : List PbField) (number : Nat) : Bool :=
  !(pbFields fs number).isEmpty

private def pbAsBytes (f : PbField) : Option (List UInt8) :=
  match f.wire, f.value with
  | 2, .bytes bs => some bs
  | _, _ => none

private def pbSubFields (f : PbField) : Option (List PbField) :=
  match pbAsBytes f with
  | none => none
  | some bs => pbDecodeList bs

private def pbGetVarint? (fs : List PbField) (number : Nat) : Option UInt64 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 0, .varint v _ => some v
    | _, _ => none
  | none => none

private def pbGetFixed32? (fs : List PbField) (number : Nat) : Option UInt32 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 5, .fixed32 bits => some bits
    | _, _ => none
  | none => none

private def pbGetFixed64? (fs : List PbField) (number : Nat) : Option UInt64 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 1, .fixed64 bits => some bits
    | _, _ => none
  | none => none

private def pbGetBytes? (fs : List PbField) (number : Nat) : Option (List UInt8) :=
  match pbSingleField? fs number with
  | some f => pbAsBytes f
  | none => none

private def pbBytesToString? (bs : List UInt8) : Option String :=
  String.fromUTF8? (ByteArray.mk bs.toArray)

private def pbGetString? (fs : List PbField) (number : Nat) : Option String :=
  match pbGetBytes? fs number with
  | none => none
  | some bs => pbBytesToString? bs

private def pbGetSub? (fs : List PbField) (number : Nat) : Option (List PbField) :=
  match pbSingleField? fs number with
  | none => none
  | some f => pbSubFields f

private def pbSubFieldsList? (fs : List PbField) (number : Nat) :
    Option (List (List PbField)) := do
  let bsList ← (pbFields fs number).mapM pbAsBytes
  bsList.mapM pbDecodeList

private def pbU64BE (v : UInt64) : List UInt8 :=
  let rec go (v : UInt64) (n : Nat) (acc : List UInt8) : List UInt8 :=
    match n with
    | 0 => acc
    | n' + 1 => go (v >>> 8) n' ((v &&& 0xff).toUInt8 :: acc)
  go v 8 []

private def pbTraceIdBytes (id : Otel.TraceId) : List UInt8 :=
  pbU64BE id.hi ++ pbU64BE id.lo

private def pbSpanIdBytes (id : Otel.SpanId) : List UInt8 :=
  pbU64BE id.value

private def pbU64Signed (v : UInt64) : Int :=
  if v < (0x8000000000000000 : UInt64) then Int.ofNat v.toNat
  else Int.negSucc ((0xffffffffffffffff : UInt64) - v).toNat

private def pbPackedU64 (bs : List UInt8) : Option (List UInt64) :=
  if bs.length % 8 != 0 then none
  else
    let data := bs.toArray
    let rec go (n : Nat) (idx : Nat) (acc : List UInt64) : Option (List UInt64) :=
      match n with
      | 0 => some acc.reverse
      | n' + 1 =>
        match pbReadLE data idx 8 with
        | none => none
        | some (v, idx') => go n' idx' (v :: acc)
    go (bs.length / 8) 0 []

private partial def pbDecodeAny (fs : List PbField) : Option PbAny :=
  match fs with
  | [f] =>
    match f.number, f.wire, f.value with
    | 1, 2, .bytes bs =>
      match pbBytesToString? bs with
      | none => none
      | some s => some (.str s)
    | 2, 0, .varint v _ =>
      if v == 0 then some (.boolean false)
      else if v == 1 then some (.boolean true)
      else none
    | 3, 0, .varint v _ => some (.integer (pbU64Signed v))
    | 4, 1, .fixed64 bits => some (.doubleBits bits)
    | 7, 2, .bytes bs => some (.rawBytes bs)
    | 5, 2, .bytes bs =>
      match pbDecodeList bs with
      | none => none
      | some sub =>
        if sub.any (fun x => x.number != 1) then none
        else
          match sub.mapM (fun x =>
            match pbAsBytes x with
            | none => none
            | some inner =>
              match pbDecodeList inner with
              | none => none
              | some innerFs => pbDecodeAny innerFs) with
          | none => none
          | some xs => some (.arr xs)
    | 6, 2, .bytes bs =>
      match pbDecodeList bs with
      | none => none
      | some sub =>
        if sub.any (fun x => x.number != 1) then none
        else
          match sub.mapM (fun x =>
            match pbAsBytes x with
            | none => none
            | some kbs =>
              match pbDecodeList kbs with
              | none => none
              | some kfs =>
                if kfs.any (fun kf => kf.number != 1 && kf.number != 2) then none
                else
                  let keyOpt : Option String :=
                    match pbSingleField? kfs 1 with
                    | none => some ""
                    | some kf =>
                      match pbAsBytes kf with
                      | none => none
                      | some kkbs => pbBytesToString? kkbs
                  match keyOpt with
                  | none => none
                  | some key =>
                    match pbSingleField? kfs 2 with
                    | none => none
                    | some vf =>
                      match pbAsBytes vf with
                      | none => none
                      | some vbs =>
                        match pbDecodeList vbs with
                        | none => none
                        | some vfs =>
                          match pbDecodeAny vfs with
                          | none => none
                          | some v => some (key, v)) with
          | none => none
          | some kvs => some (.kv kvs)
    | _, _, _ => none
  | _ => none

private def pbDecodeKeyValueField (f : PbField) : Option (String × PbAny) := do
  let bs ← pbAsBytes f
  let fs ← pbDecodeList bs
  if fs.any (fun x => x.number != 1 && x.number != 2) then none else
  let key ← match pbSingleField? fs 1 with
    | none => some ""
    | some kf => do
      let kbs ← pbAsBytes kf
      pbBytesToString? kbs
  let vf ← pbSingleField? fs 2
  let vbs ← pbAsBytes vf
  let vfs ← pbDecodeList vbs
  let v ← pbDecodeAny vfs
  some (key, v)

private def pbDecodeAttributes (fs : List PbField) (number : Nat) :
    Option (List (String × PbAny)) :=
  (pbFields fs number).mapM pbDecodeKeyValueField

private def pbAttr? (attrs : Option (List (String × PbAny))) (key : String) :
    Option PbAny :=
  match attrs with
  | none => none
  | some xs => (xs.find? (fun entry => entry.1 == key)).map (fun entry => entry.2)

private def pbGetAny? (fs : List PbField) (number : Nat) : Option PbAny := do
  let sub ← pbGetSub? fs number
  pbDecodeAny sub

private def pbFirstResourceInfo (bytes : ByteArray) (outer inner : Nat) :
    Option (List PbField × List PbField) := do
  let top ← pbDecode bytes
  let groups ← pbSubFieldsList? top outer
  let group ← groups[0]?
  let resourceBytes ← pbAsBytes
    (match pbSingleField? group 1 with
     | some f => f
     | none => { number := 1, wire := 2, value := .bytes [] })
  let resourceFs ← pbDecodeList resourceBytes
  let scopes ← pbSubFieldsList? group inner
  let scopeContainer ← scopes[0]?
  let scopeFs ← do
    let rf ← match pbSingleField? scopeContainer 1 with
      | some f => pure f
      | none => pure ({ number := 1, wire := 2, value := .bytes [] } : PbField)
    match pbAsBytes rf with
    | some bs => pbDecodeList bs
    | none => pure []
  pure (resourceFs, scopeFs)

private def pbTraceFirstSpan (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rss ← pbSubFieldsList? top 1
  let rs ← rss[0]?
  let scs ← pbSubFieldsList? rs 2
  let sc ← scs[0]?
  let spans ← pbSubFieldsList? sc 2
  spans[0]?

private def pbTraceResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rss ← pbSubFieldsList? top 1
  let rs ← rss[0]?
  pbGetSub? rs 1

private def pbTraceScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rss ← pbSubFieldsList? top 1
  let rs ← rss[0]?
  let scs ← pbSubFieldsList? rs 2
  let sc ← scs[0]?
  pbGetSub? sc 1

private def pbTraceSpans (bytes : ByteArray) : Option (List (List PbField)) := do
  let top ← pbDecode bytes
  let rss ← pbSubFieldsList? top 1
  let rs ← rss[0]?
  let scs ← pbSubFieldsList? rs 2
  let sc ← scs[0]?
  pbSubFieldsList? sc 2

private def pbLogFirstRecord (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rls ← pbSubFieldsList? top 1
  let rl ← rls[0]?
  let sls ← pbSubFieldsList? rl 2
  let sl ← sls[0]?
  let recs ← pbSubFieldsList? sl 2
  recs[0]?

private def pbLogResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rls ← pbSubFieldsList? top 1
  let rl ← rls[0]?
  pbGetSub? rl 1

private def pbLogScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rls ← pbSubFieldsList? top 1
  let rl ← rls[0]?
  let sls ← pbSubFieldsList? rl 2
  let sl ← sls[0]?
  pbGetSub? sl 1

private def pbMetricFirstMetric (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rms ← pbSubFieldsList? top 1
  let rm ← rms[0]?
  let sms ← pbSubFieldsList? rm 2
  let sm ← sms[0]?
  let ms ← pbSubFieldsList? sm 2
  ms[0]?

private def pbMetricResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rms ← pbSubFieldsList? top 1
  let rm ← rms[0]?
  pbGetSub? rm 1

private def pbMetricScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let top ← pbDecode bytes
  let rms ← pbSubFieldsList? top 1
  let rm ← rms[0]?
  let sms ← pbSubFieldsList? rm 2
  let sm ← sms[0]?
  pbGetSub? sm 1

end PcProtoOracle

open PcProtoOracle

private def pc2TraceId : Otel.TraceId := ⟨1, 2⟩
private def pc2SpanId : Otel.SpanId := ⟨3⟩

private def pc2Env : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
  , ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf")
  , ("OTEL_EXPORTER_OTLP_TIMEOUT", "1234")
  , ("OTEL_EXPORTER_OTLP_HEADERS", "X-Config=yes") ]

private def pc2CtEnv : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
  , ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf")
  , ("OTEL_EXPORTER_OTLP_TIMEOUT", "1234")
  , ("OTEL_EXPORTER_OTLP_HEADERS",
      "Content-Type=application/custom,X-A=1,content-type=text/plain,X-B=2") ]

private def pc2Metric : Otel.MetricData :=
  .sum { name := "pc2-metric"
         points :=
           [{ timeUnixNano := 40
              value := .int 5
              attributes := [("route", Otel.Value.string "/orders")] }] }

private def checkPc2TraceBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbTraceFirstSpan body with
  | none =>
      check h s!"{label} decodes trace protobuf wire body" false
        "could not locate ResourceSpans/ScopeSpans/Span"
  | some sp =>
      let expectedTid := pbTraceIdBytes phSpan.ctx.traceId
      let expectedSid := pbSpanIdBytes phSpan.ctx.spanId
      let tidOk := pbGetBytes? sp 1 == some expectedTid
      let sidOk := pbGetBytes? sp 2 == some expectedSid
      let nameOk := pbGetString? sp 5 == some phSpan.name
      check h s!"{label} affirmative control decoder extracts traceId/spanId/name"
        (tidOk && sidOk && nameOk)
      checkEq h s!"{label} traceId exact 16 BE bytes"
        (pbGetBytes? sp 1) (some expectedTid)
      checkEq h s!"{label} spanId exact 8 BE bytes"
        (pbGetBytes? sp 2) (some expectedSid)
      checkEq h s!"{label} span name" (pbGetString? sp 5) (some phSpan.name)
      checkEq h s!"{label} span kind varint"
        ((pbGetVarint? sp 6).map UInt64.toNat) (some 1)
      checkEq h s!"{label} startTimeUnixNano fixed64"
        ((pbGetFixed64? sp 7).map UInt64.toNat) (some phSpan.startUnixNano)
      checkEq h s!"{label} endTimeUnixNano fixed64"
        ((pbGetFixed64? sp 8).map UInt64.toNat) (some phSpan.endUnixNano)
      check h s!"{label} status submessage field 15 present"
        ((pbGetSub? sp 15).isSome)
      check h s!"{label} parentSpanId field 4 absent"
        (!pbHasField sp 4)

private def checkPc2LogBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbLogFirstRecord body with
  | none =>
      check h s!"{label} decodes log protobuf wire body" false
        "could not locate ResourceLogs/ScopeLogs/LogRecord"
  | some rec =>
      let bodyOk := pbGetAny? rec 5 == some (PbAny.str "ph-log")
      let severityOk :=
        pbGetVarint? rec 2 == some 9 && pbGetString? rec 3 == some "INFO"
      check h s!"{label} affirmative control decoder extracts body and severity"
        (bodyOk && severityOk)
      checkEq h s!"{label} timeUnixNano fixed64"
        ((pbGetFixed64? rec 1).map UInt64.toNat) (some phLog.timeUnixNano)
      checkEq h s!"{label} severityNumber varint 9"
        (pbGetVarint? rec 2) (some 9)
      checkEq h s!"{label} severityText UTF-8"
        (pbGetString? rec 3) (some "INFO")
      checkEq h s!"{label} body AnyValue oneof is field 1 stringValue"
        ((pbGetSub? rec 5).map pbAllFieldNumbers) (some [1])
      checkEq h s!"{label} body stringValue"
        (pbGetAny? rec 5) (some (PbAny.str "ph-log"))
      checkEq h s!"{label} observedTimeUnixNano fixed64"
        ((pbGetFixed64? rec 11).map UInt64.toNat) (some phLog.observedTimeUnixNano)
      check h s!"{label} span context fields 9 and 10 absent"
        (!pbHasField rec 9 && !pbHasField rec 10)

private def checkPc2MetricBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbMetricFirstMetric body with
  | none =>
      check h s!"{label} decodes metric protobuf wire body" false
        "could not locate ResourceMetrics/ScopeMetrics/Metric"
  | some m =>
      checkEq h s!"{label} metric name" (pbGetString? m 1) (some "pc2-metric")
      let sumFs? := pbGetSub? m 7
      check h s!"{label} selected data oneof field 7 Sum present" sumFs?.isSome
      check h s!"{label} gauge and histogram fields absent"
        (!pbHasField m 5 && !pbHasField m 9)
      match sumFs? with
      | none => pure ()
      | some sumFs =>
          checkEq h s!"{label} sum aggregationTemporality cumulative 2"
            (pbGetVarint? sumFs 2) (some 2)
          checkEq h s!"{label} sum isMonotonic true 1"
            (pbGetVarint? sumFs 3) (some 1)
          match pbSubFieldsList? sumFs 1 with
          | none =>
              check h s!"{label} sum data points decode" false "missing field 1"
          | some dps =>
              checkEq h s!"{label} sum has one data point" dps.length 1
              match dps with
              | [dp] =>
                  checkEq h s!"{label} data point timeUnixNano fixed64"
                    ((pbGetFixed64? dp 3).map UInt64.toNat) (some 40)
                  checkEq h s!"{label} data point asInt sfixed64 value"
                    (pbGetFixed64? dp 6) (some 5)
                  check h s!"{label} data point asInt wire type is fixed64"
                    ((pbSingleField? dp 6).map (fun f => f.wire) == some 1)
                  checkEq h s!"{label} data point attributes preserved"
                    (pbDecodeAttributes dp 7)
                    (some [("route", PbAny.str "/orders")])
                  let metricOk :=
                    pbGetString? m 1 == some "pc2-metric" &&
                      pbGetFixed64? dp 6 == some 5
                  check h s!"{label} affirmative control decoder extracts metric name and point"
                    metricOk
              | _ => pure ()

private def checkPc2Signal {α : Type} (h : Harness) (signal expectedUrl : String)
    (records : List α)
    (build : Otel.Config → Tr → Except Otel.ExportError (Otel.Exporter α))
    (decodeCheck : String → ByteArray → IO Unit) : IO Unit := do
  let parsed := Otel.Config.parse pc2Env
  let requests ← IO.mkRef ([] : List HttpReq)
  let transport := recordingTransport requests
    (fun _ => pure (Except.ok ({ status := 200 } : HttpResp)))
  match build parsed.config transport with
  | Except.error e =>
      check h s!"PC2 {signal} protobuf exporter constructs" false (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.error e =>
          check h s!"PC2 {signal} nonempty protobuf export succeeds" false (errText e)
      | Except.ok () =>
          let reqs ← requests.get
          checkEq h s!"PC2 {signal} nonempty protobuf batch sends one request"
            reqs.length 1
          match reqs with
          | [req] =>
              checkEq h s!"PC2 {signal} method is POST" req.method "POST"
              checkEq h s!"PC2 {signal} url is configured signal endpoint"
                req.url expectedUrl
              checkEq h s!"PC2 {signal} timeout is configured 1234"
                req.timeoutMs 1234
              checkEq h s!"PC2 {signal} default protobuf Content-Type precedes configured headers"
                req.headers
                [("Content-Type", "application/x-protobuf"), ("X-Config", "yes")]
              decodeCheck s!"PC2 {signal}" req.body.toUTF8
          | _ => pure ()
          requests.set []
          match ← exporter.export [] with
          | Except.error e =>
              check h s!"PC2 {signal} empty protobuf batch export succeeds" false
                (errText e)
          | Except.ok () =>
              let emptyReqs ← requests.get
              checkEq h s!"PC2 {signal} empty batch sends one request"
                emptyReqs.length 1
              match emptyReqs with
              | [req] =>
                  checkEq h s!"PC2 {signal} empty batch body is zero bytes"
                    req.body.toUTF8.size 0
                  checkEq h s!"PC2 {signal} empty batch timeout unchanged"
                    req.timeoutMs 1234
                  checkEq h s!"PC2 {signal} empty batch headers unchanged"
                    req.headers
                    [("Content-Type", "application/x-protobuf"), ("X-Config", "yes")]
              | _ => pure ()

  let ctParsed := Otel.Config.parse pc2CtEnv
  checkEq h s!"PC2 {signal} configured Content-Type env parsed without warnings"
    ctParsed.warnings ([] : List Otel.Warning)
  let ctRequests ← IO.mkRef ([] : List HttpReq)
  let ctTransport := recordingTransport ctRequests
    (fun _ => pure (Except.ok ({ status := 200 } : HttpResp)))
  match build ctParsed.config ctTransport with
  | Except.error e =>
      check h s!"PC2 {signal} configured Content-Type exporter constructs" false
        (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.error e =>
          check h s!"PC2 {signal} configured Content-Type export succeeds" false
            (errText e)
      | Except.ok () =>
          let reqs ← ctRequests.get
          checkEq h s!"PC2 {signal} configured Content-Type sends one request"
            reqs.length 1
          match reqs with
          | [req] =>
              checkEq h s!"PC2 {signal} configured Content-Type kept once in order"
                req.headers
                [ ("Content-Type", "application/custom"), ("X-A", "1"), ("X-B", "2") ]
              checkEq h s!"PC2 {signal} configured Content-Type timeout unchanged"
                req.timeoutMs 1234
              decodeCheck s!"PC2 {signal} configured Content-Type body"
                req.body.toUTF8
          | _ => pure ()

private def checkPc2Errors {α : Type} (h : Harness) (signal : String)
    (records : List α)
    (build : Otel.Config → Tr → Except Otel.ExportError (Otel.Exporter α)) :
    IO Unit := do
  let parsed := Otel.Config.parse pc2Env
  let runWith (reply : HttpReq → IO (Except Otel.ExportError HttpResp)) :
      IO (Except Otel.ExportError Unit) := do
    let requests ← IO.mkRef ([] : List HttpReq)
    let transport := recordingTransport requests reply
    match build parsed.config transport with
    | Except.error e => pure (Except.error e)
    | Except.ok exporter => exporter.export records
  for status in [200, 204] do
    let res ← runWith fun _ =>
      pure (Except.ok ({ status := status } : HttpResp))
    match res with
    | Except.ok () =>
        check h s!"PC2 {signal} protobuf {status} returns ok" true
    | Except.error e =>
        check h s!"PC2 {signal} protobuf {status} returns ok" false (errText e)
  let res503 ← runWith fun _ =>
    pure (Except.ok ({ status := 503, body := "busy" } : HttpResp))
  match res503 with
  | Except.ok () =>
      check h s!"PC2 {signal} protobuf 503 is an error" false "returned ok"
  | Except.error e =>
      checkEq h s!"PC2 {signal} protobuf 503 operation is export"
        e.operation "export"
      checkEq h s!"PC2 {signal} protobuf 503 status preserved"
        e.status (some 503)
      check h s!"PC2 {signal} protobuf 503 message names HTTP failure"
        (e.message.contains "HTTP" && e.message.contains "failed")
        s!"message was '{e.message}'"
      checkEq h s!"PC2 {signal} protobuf 503 details carry response body"
        e.details "busy"
  let resTransport ← runWith fun _ =>
    pure (Except.error
      { operation := "transport", message := "boom", details := "d",
        status := some 7 })
  match resTransport with
  | Except.ok () =>
      check h s!"PC2 {signal} protobuf transport error surfaces" false
        "returned ok"
  | Except.error e =>
      checkEq h s!"PC2 {signal} protobuf transport error operation becomes export"
        e.operation "export"
      checkEq h s!"PC2 {signal} protobuf transport error preserves message"
        e.message "boom"
      checkEq h s!"PC2 {signal} protobuf transport error preserves details"
        e.details "d"
      checkEq h s!"PC2 {signal} protobuf transport error preserves status"
        e.status (some 7)
  let resThrow ← runWith fun _ => throw (IO.userError "wire down")
  match resThrow with
  | Except.ok () =>
      check h s!"PC2 {signal} protobuf thrown transport error surfaces" false
        "returned ok"
  | Except.error e =>
      checkEq h s!"PC2 {signal} protobuf thrown error operation is export"
        e.operation "export"
      checkEq h s!"PC2 {signal} protobuf thrown error has no status"
        e.status (none : Option Nat)
      check h s!"PC2 {signal} protobuf thrown error message names signal and transport"
        (e.message.contains signal && e.message.contains "transport")
        s!"message was '{e.message}'"
      check h s!"PC2 {signal} protobuf thrown error details include cause"
        (e.details.contains "wire down") s!"details was '{e.details}'"

private def checkPc2Install (h : Harness) : IO Unit := do
  let parsed := Otel.Config.parse pc2Env
  checkEq h "PC2 install parsed warnings empty"
    parsed.warnings ([] : List Otel.Warning)
  for (sigLabel, sc) in
      ([("traces", parsed.config.traces), ("logs", parsed.config.logs),
        ("metrics", parsed.config.metrics)] : List (String × Otel.SignalConfig)) do
    check h s!"PC2 install {sigLabel} parsed protocol accepted non-json"
      (acceptedNonJson sc.protocol) s!"protocol was {reprStr sc.protocol}"
    check h s!"PC2 install {sigLabel} parsed protocol is not httpJson"
      (sc.protocol != .httpJson) s!"protocol was {reprStr sc.protocol}"
  let requests ← IO.mkRef ([] : List HttpReq)
  let warns ← IO.mkRef ([] : List String)
  let failures ← IO.mkRef ([] : List Otel.ExportFailure)
  let manualClock ← Otel.Testing.ManualClock.new 0 0
  let transport := recordingTransport requests
    (fun _ => pure (Except.ok ({ status := 200 } : HttpResp)))
  let opts : Otel.Install.Options :=
    { clock := manualClock.clock
      otlpBackends := [Otel.Export.OtlpHttpBackend.backend transport]
      errorReporter := fun failure => failures.modify (· ++ [failure])
      newTraceId := pure pc2TraceId
      newSpanId := pure pc2SpanId
      warn := fun message => warns.modify (· ++ [message]) }
  let bundle ← Otel.Install.installFromParseResult parsed opts
  checkEq h "PC2 install bundle warnings empty"
    bundle.warnings ([] : List Otel.Install.InstallWarning)
  checkEq h "PC2 install warn sink receives no messages"
    (← warns.get) ([] : List String)
  checkEq h "PC2 install active signals all three"
    bundle.activeSignals
    ([Otel.Signal.traces, Otel.Signal.logs, Otel.Signal.metrics] : List Otel.Signal)
  check h "PC2 install bundle is active not inert" (!bundle.isInert)
  let drained ← runBounded bundle.shutdown 3000
  check h "PC2 install bundle shutdown completes bounded" drained.isSome

private def checkPc2 (h : Harness) : IO Unit := do
  checkPc2Install h
  checkPc2Signal h "traces" "http://127.0.0.1:4318/v1/traces" [phSpan]
    (fun cfg transport => Otel.Export.OtlpHttp.tracesExporter cfg transport)
    (checkPc2TraceBody h)
  checkPc2Signal h "logs" "http://127.0.0.1:4318/v1/logs" [phLog]
    (fun cfg transport => Otel.Export.OtlpHttp.logsExporter cfg transport)
    (checkPc2LogBody h)
  checkPc2Signal h "metrics" "http://127.0.0.1:4318/v1/metrics" [pc2Metric]
    (fun cfg transport => Otel.Export.OtlpHttp.metricsExporter cfg transport)
    (checkPc2MetricBody h)
  checkPc2Errors h "traces" [phSpan]
    (fun cfg transport => Otel.Export.OtlpHttp.tracesExporter cfg transport)
  checkPc2Errors h "logs" [phLog]
    (fun cfg transport => Otel.Export.OtlpHttp.logsExporter cfg transport)
  checkPc2Errors h "metrics" [pc2Metric]
    (fun cfg transport => Otel.Export.OtlpHttp.metricsExporter cfg transport)

/-! PC3 — Binary-safe loopback HTTP/1.1 collector for all three `http/protobuf` signals. -/

private structure Pc3Captured where
  method : String
  path : String
  head : String
  body : ByteArray

private partial def pc3ReadRequest (client : Std.Async.TCP.Socket.Client)
    (buf : ByteArray) : IO (String × ByteArray) := do
  match findHeaderEnd buf 0 with
  | none =>
      match ← Std.Async.Async.block
          (Std.Async.TCP.Socket.Client.recv? client 4096) with
      | some chunk => pc3ReadRequest client (buf ++ chunk)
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
        pure (head, bodyBytes)
      else
        match ← Std.Async.Async.block
            (Std.Async.TCP.Socket.Client.recv? client 4096) with
        | some chunk => pc3ReadRequest client (buf ++ chunk)
        | none => throw (IO.userError "connection closed before request body")

private def pc3HasLine (head line : String) : Bool :=
  (head.splitOn "\r\n").any (fun l => l == line)

private def pc3InsertString (s : String) : List String → List String
  | [] => [s]
  | x :: xs =>
      if (compare s x) != .gt then s :: x :: xs
      else x :: pc3InsertString s xs

private def pc3SortStrings (xs : List String) : List String :=
  xs.foldl (fun acc s => pc3InsertString s acc) []

private def pc3AwaitRequests (requests : IO.Ref (List Pc3Captured)) (count : Nat)
    (timeoutMs : Nat := 3000) : IO (List Pc3Captured) := do
  let mut waited := 0
  let mut reqs ← requests.get
  while reqs.length < count && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
    reqs ← requests.get
  pure reqs

private def pc3TraceId : Otel.TraceId :=
  ⟨0x80ff01fe0203fd04, 0x0506fb0708fc0b0a⟩

private def pc3SpanId : Otel.SpanId := ⟨0x8f0e0d0c0b0a0908⟩

private def pc3ServiceName : String := "pc3-service"
private def pc3SpanStart : Nat := 1700000000000000100
private def pc3SpanEnd : Nat := 1700000000000000200
private def pc3LogTime : Nat := 1700000000000000300
private def pc3MetricTime : Nat := 1700000000000000400
private def pc3MetricStart : Nat := 1700000000000000000

private def checkPc3Resource (h : Harness) (label : String)
    (resFsOpt : Option (List PbField)) : IO Unit := do
  match resFsOpt with
  | none =>
      check h s!"{label} resource envelope present" false "missing resource submessage"
  | some resFs =>
      let attrs := pbDecodeAttributes resFs 1
      checkEq h s!"{label} resource service.name"
        (pbAttr? attrs "service.name") (some (PbAny.str pc3ServiceName))
      checkEq h s!"{label} resource telemetry.sdk.name"
        (pbAttr? attrs "telemetry.sdk.name") (some (PbAny.str "leanin-otel"))
      checkEq h s!"{label} resource telemetry.sdk.language"
        (pbAttr? attrs "telemetry.sdk.language") (some (PbAny.str "lean"))
      checkEq h s!"{label} resource telemetry.sdk.version"
        (pbAttr? attrs "telemetry.sdk.version") (some (PbAny.str "0.1.0"))

private def checkPc3Scope (h : Harness) (label : String)
    (scopeFsOpt : Option (List PbField)) : IO Unit := do
  match scopeFsOpt with
  | none =>
      check h s!"{label} scope envelope present" false "missing scope submessage"
  | some scopeFs =>
      checkEq h s!"{label} scope name" (pbGetString? scopeFs 1) (some "leanin-otel")
      checkEq h s!"{label} scope version" (pbGetString? scopeFs 2) (some "0.1.0")

private def checkPc3TraceBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbDecode body with
  | none =>
      check h s!"{label} decodes raw trace protobuf body" false "wire decode failed"
  | some top =>
      checkEq h s!"{label} top-level ResourceSpans count"
        (pbFields top 1).length 1
      checkPc3Resource h label (pbTraceResourceFs body)
      checkPc3Scope h label (pbTraceScopeFs body)
      match pbTraceSpans body with
      | none =>
          check h s!"{label} span envelope present" false "missing span list"
      | some spans =>
          checkEq h s!"{label} span count" spans.length 1
          match spans with
          | [sp] =>
              let expectedTid := pbTraceIdBytes pc3TraceId
              let expectedSid := pbSpanIdBytes pc3SpanId
              let tidOk := pbGetBytes? sp 1 == some expectedTid
              let sidOk := pbGetBytes? sp 2 == some expectedSid
              let nameOk := pbGetString? sp 5 == some "pc3-span"
              check h s!"{label} affirmative control decoder extracts traceId/spanId/name"
                (tidOk && sidOk && nameOk)
              check h s!"{label} traceId fixture contains bytes >= 0x80"
                (expectedTid.any (fun b => b.toNat >= 0x80))
              checkEq h s!"{label} traceId exact 16 BE bytes"
                (pbGetBytes? sp 1) (some expectedTid)
              checkEq h s!"{label} spanId exact 8 BE bytes"
                (pbGetBytes? sp 2) (some expectedSid)
              checkEq h s!"{label} span name" (pbGetString? sp 5) (some "pc3-span")
              checkEq h s!"{label} span kind internal varint"
                ((pbGetVarint? sp 6).map UInt64.toNat) (some 1)
              checkEq h s!"{label} startTimeUnixNano fixed64"
                ((pbGetFixed64? sp 7).map UInt64.toNat) (some pc3SpanStart)
              checkEq h s!"{label} endTimeUnixNano fixed64"
                ((pbGetFixed64? sp 8).map UInt64.toNat) (some pc3SpanEnd)
              match pbGetSub? sp 15 with
              | none =>
                  check h s!"{label} status submessage field 15 present" false
                    "missing status"
              | some statusFs =>
                  checkEq h s!"{label} status code ok is 1"
                    (pbGetVarint? statusFs 3) (some 1)
                  checkEq h s!"{label} status message"
                    (pbGetString? statusFs 2) (some "done")
              check h s!"{label} parentSpanId field 4 absent" (!pbHasField sp 4)
          | _ => pure ()

private def checkPc3LogBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbDecode body with
  | none =>
      check h s!"{label} decodes raw log protobuf body" false "wire decode failed"
  | some top =>
      checkEq h s!"{label} top-level ResourceLogs count"
        (pbFields top 1).length 1
      checkPc3Resource h label (pbLogResourceFs body)
      checkPc3Scope h label (pbLogScopeFs body)
      match pbLogFirstRecord body with
      | none =>
          check h s!"{label} log record present" false "missing log record"
      | some rec =>
          let bodyOk := pbGetAny? rec 5 == some (PbAny.str "pc3-log")
          let severityOk :=
            pbGetVarint? rec 2 == some 9 && pbGetString? rec 3 == some "INFO"
          check h s!"{label} affirmative control decoder extracts body and severity"
            (bodyOk && severityOk)
          checkEq h s!"{label} timeUnixNano fixed64"
            ((pbGetFixed64? rec 1).map UInt64.toNat) (some pc3LogTime)
          checkEq h s!"{label} observedTimeUnixNano fixed64"
            ((pbGetFixed64? rec 11).map UInt64.toNat) (some pc3LogTime)
          checkEq h s!"{label} severityNumber varint 9"
            (pbGetVarint? rec 2) (some 9)
          checkEq h s!"{label} severityText UTF-8"
            (pbGetString? rec 3) (some "INFO")
          checkEq h s!"{label} body AnyValue oneof is field 1 stringValue"
            ((pbGetSub? rec 5).map pbAllFieldNumbers) (some [1])
          checkEq h s!"{label} body stringValue"
            (pbGetAny? rec 5) (some (PbAny.str "pc3-log"))
          check h s!"{label} span context fields 9 and 10 absent"
            (!pbHasField rec 9 && !pbHasField rec 10)

private def checkPc3MetricBody (h : Harness) (label : String) (body : ByteArray) :
    IO Unit := do
  match pbDecode body with
  | none =>
      check h s!"{label} decodes raw metric protobuf body" false "wire decode failed"
  | some top =>
      checkEq h s!"{label} top-level ResourceMetrics count"
        (pbFields top 1).length 1
      checkPc3Resource h label (pbMetricResourceFs body)
      checkPc3Scope h label (pbMetricScopeFs body)
      match pbMetricFirstMetric body with
      | none =>
          check h s!"{label} metric present" false "missing metric"
      | some m =>
          checkEq h s!"{label} metric name" (pbGetString? m 1) (some "pc3-metric")
          let sumFs? := pbGetSub? m 7
          check h s!"{label} selected data oneof field 7 Sum present" sumFs?.isSome
          check h s!"{label} gauge and histogram fields absent"
            (!pbHasField m 5 && !pbHasField m 9)
          match sumFs? with
          | none => pure ()
          | some sumFs =>
              checkEq h s!"{label} sum aggregationTemporality cumulative 2"
                (pbGetVarint? sumFs 2) (some 2)
              checkEq h s!"{label} sum isMonotonic true 1"
                (pbGetVarint? sumFs 3) (some 1)
              match pbSubFieldsList? sumFs 1 with
              | none =>
                  check h s!"{label} sum data points decode" false "missing field 1"
              | some dps =>
                  checkEq h s!"{label} sum has one data point" dps.length 1
                  match dps with
                  | [dp] =>
                      checkEq h s!"{label} data point timeUnixNano fixed64"
                        ((pbGetFixed64? dp 3).map UInt64.toNat) (some pc3MetricTime)
                      checkEq h s!"{label} data point startUnixNano fixed64"
                        ((pbGetFixed64? dp 2).map UInt64.toNat) (some pc3MetricStart)
                      checkEq h s!"{label} data point asInt sfixed64 value"
                        (pbGetFixed64? dp 6) (some 7)
                      checkEq h s!"{label} data point attributes preserved"
                        (pbDecodeAttributes dp 7)
                        (some [("route", PbAny.str "/orders")])
                      let metricOk :=
                        pbGetString? m 1 == some "pc3-metric" &&
                          pbGetFixed64? dp 6 == some 7
                      check h s!"{label} affirmative control decoder extracts metric name and point"
                        metricOk
                  | _ => pure ()

private def checkPc3 (h : Harness) : IO Unit := do
  let (server, port) ← startServer
  let stop ← IO.mkRef false
  let requests ← IO.mkRef ([] : List Pc3Captured)
  let serverTask ← IO.asTask do
    let mut handled := 0
    while handled < 8 && !(← stop.get) do
      match ← Std.Async.TCP.Socket.Server.tryAccept server with
      | none => IO.sleep 1
      | some client =>
          let (head, body) ← pc3ReadRequest client ByteArray.empty
          let firstLine := (head.splitOn "\r\n").headD ""
          match firstLine.splitOn " " with
          | method :: target :: _ =>
              requests.modify (· ++
                [{ method := method, path := target, head := head, body := body }])
              let raw :=
                "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
              Std.Async.Async.block
                (Std.Async.TCP.Socket.Client.send client raw.toUTF8)
              Std.Async.Async.block
                (Std.Async.TCP.Socket.Client.shutdown client)
              handled := handled + 1
          | _ => throw (IO.userError "malformed HTTP request line")
  try
    let env : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"http://127.0.0.1:{port.toNat}")
      , ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf")
      , ("OTEL_SERVICE_NAME", pc3ServiceName)
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Otel.Config.parse env
    let failures ← IO.mkRef ([] : List Otel.ExportFailure)
    let warns ← IO.mkRef ([] : List String)
    let manualClock ← Otel.Testing.ManualClock.new pc3MetricStart 0
    let opts : Otel.Install.Options :=
      { clock := manualClock.clock
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend]
        errorReporter := fun failure => failures.modify (· ++ [failure])
        newTraceId := pure pc3TraceId
        newSpanId := pure pc3SpanId
        warn := fun message => warns.modify (· ++ [message]) }
    let bundle ← Otel.Install.installFromParseResult parsed opts
    checkEq h "PC3 parse warnings empty"
      parsed.warnings ([] : List Otel.Warning)
    for (sigLabel, sc) in
        ([("traces", parsed.config.traces), ("logs", parsed.config.logs),
          ("metrics", parsed.config.metrics)] : List (String × Otel.SignalConfig)) do
      check h s!"PC3 parsed {sigLabel} protocol accepted non-json"
        (acceptedNonJson sc.protocol) s!"protocol was {reprStr sc.protocol}"
      check h s!"PC3 parsed {sigLabel} protocol is not httpJson"
        (sc.protocol != .httpJson) s!"protocol was {reprStr sc.protocol}"
    checkEq h "PC3 bundle warnings empty"
      bundle.warnings ([] : List Otel.Install.InstallWarning)
    checkEq h "PC3 warn sink receives no messages"
      (← warns.get) ([] : List String)
    checkEq h "PC3 active signals all three"
      bundle.activeSignals
      ([Otel.Signal.traces, Otel.Signal.logs, Otel.Signal.metrics] : List Otel.Signal)
    check h "PC3 bundle is active not inert" (!bundle.isInert)

    let _ ← manualClock.setUnixNanos pc3SpanStart
    let span ← bundle.tracer.startSpan "pc3-span"
    let _ ← manualClock.setUnixNanos pc3SpanEnd
    span.setStatus { code := .ok, message := "done" }
    span.endSpan
    let _ ← manualClock.setUnixNanos pc3LogTime
    Otel.Logger.info bundle.logger (Otel.Value.string "pc3-log")
    let counter ← bundle.meter.counter "pc3-metric" {}
    counter.addInt 7 [("route", Otel.Value.string "/orders")]
    let _ ← manualClock.setUnixNanos pc3MetricTime
    let drained ← runBounded bundle.shutdown 5000
    check h "PC3 shutdown completes bounded" drained.isSome
    checkEq h "PC3 no export failures reported"
      (← failures.get) ([] : List Otel.ExportFailure)

    let awaited ← runBounded (pc3AwaitRequests requests 3 3000) 4000
    let reqs := match awaited with
      | some rs => rs
      | none => []
    check h "PC3 collector received exactly three requests"
      (awaited.isSome && reqs.length == 3)
      s!"awaited settled: {awaited.isSome}, captured: {reqs.length}"
    check h "PC3 every request method is POST"
      (reqs.all (fun req => req.method == "POST"))
    checkEq h "PC3 request paths are exactly traces logs metrics"
      (pc3SortStrings (reqs.map (·.path)))
      ["/v1/logs", "/v1/metrics", "/v1/traces"]
    check h "PC3 request heads carry loopback Host, protobuf Content-Type, exact Content-Length and HTTP/1.1 POST line"
      (reqs.all fun req =>
        match parseRequestHead req.head with
        | some parsed =>
            parsed.method == "POST" && parsed.target == req.path &&
              parsed.version == "HTTP/1.1" &&
              requestHeader? parsed "Host" == some s!"127.0.0.1:{port.toNat}" &&
              requestHeader? parsed "Content-Type" == some "application/x-protobuf" &&
              requestHeader? parsed "Content-Length" == some s!"{req.body.size}" &&
              req.head.endsWith "\r\n\r\n"
        | none => false)
    check h "PC3 captured bodies are nonempty raw bytes"
      (reqs.all (fun req => req.body.size > 0))
    match reqs.find? (fun req => req.path == "/v1/traces") with
    | none =>
        check h "PC3 traces request captured" false "no /v1/traces request"
    | some req => checkPc3TraceBody h "PC3 traces" req.body
    match reqs.find? (fun req => req.path == "/v1/logs") with
    | none =>
        check h "PC3 logs request captured" false "no /v1/logs request"
    | some req => checkPc3LogBody h "PC3 logs" req.body
    match reqs.find? (fun req => req.path == "/v1/metrics") with
    | none =>
        check h "PC3 metrics request captured" false "no /v1/metrics request"
    | some req => checkPc3MetricBody h "PC3 metrics" req.body
  finally
    stop.set true
    let _ ← awaitTask serverTask 3000

private abbrev TlsCollectorChild := IO.Process.Child
  { stdin := .piped, stdout := .piped, stderr := .inherit }

private structure TlsCollector where
  child : TlsCollectorChild
  port : UInt16
  outPath : System.FilePath
  stop : IO Unit

private def repoRootPath : IO System.FilePath := do
  let candidate := System.FilePath.mk "../.."
  if ← System.FilePath.pathExists (candidate / "lakefile.lean") then
    pure candidate
  else
    pure (System.FilePath.mk ".")

private def tlsCaPath : IO String := do
  let root ← repoRootPath
  pure (root / "tests" / "http" / "certs" / "ca.pem").toString

private def parseTlsReady (line : String) : Option (String × UInt16) :=
  match Lean.Json.parse (line.trimAscii.toString) with
  | .error _ => none
  | .ok j =>
      match j.getObjVal? "addr" with
      | .error _ => none
      | .ok v =>
          match v.getStr? with
          | .error _ => none
          | .ok addr =>
              match addr.splitOn ":" with
              | [host, portRaw] =>
                  match portRaw.toNat? with
                  | some port =>
                      if port > 0 && port <= 65535 then
                        some (host, UInt16.ofNat port)
                      else none
                  | none => none
              | _ => none

private def abortTlsStart {α : Type} (child : TlsCollectorChild) (outPath : System.FilePath)
    (message : String) : IO α := do
  try child.kill catch _ => pure ()
  let _ ← runBounded child.wait 2000
  try IO.FS.removeFile outPath catch _ => pure ()
  throw (IO.userError message)

private def startTlsCollector (mode : String) : IO TlsCollector := do
  let root ← repoRootPath
  let script := (root / "tests" / "http" / "tls_collector.py").toString
  let cert := (root / "tests" / "http" / "certs" / "server.crt").toString
  let key := (root / "tests" / "http" / "certs" / "server.key").toString
  let (outHandle, outPath) ← IO.FS.createTempFile
  outHandle.flush
  let child : TlsCollectorChild ← IO.Process.spawn {
    cmd := "python3"
    args := #["-B", script, "--cert", cert, "--key", key, "--mode", mode,
      "--out", outPath.toString, "--watch-stdin"]
    stdin := .piped
    stdout := .piped
    stderr := .inherit }
  match ← runBounded child.stdout.getLine 5000 with
  | none =>
      abortTlsStart child outPath
        s!"TLS collector ({mode}) did not print a ready line within 5000 ms"
  | some line =>
      match parseTlsReady line with
      | none =>
          abortTlsStart child outPath
            s!"TLS collector ({mode}) printed an unparseable ready line: '{line}'"
      | some (host, port) =>
          if host != "127.0.0.1" then
            abortTlsStart child outPath
              s!"TLS collector ({mode}) bound unexpected host '{host}'"
          else
            let stop : IO Unit := do
              try child.kill catch _ => pure ()
              let _ ← runBounded child.wait 3000
              pure ()
            pure { child := child, port := port, outPath := outPath, stop := stop }

private def withTlsCollector {α : Type} (mode : String) (body : TlsCollector → IO α) :
    IO α := do
  let c ← startTlsCollector mode
  try
    let result ← body c
    try c.stop catch _ => pure ()
    try IO.FS.removeFile c.outPath catch _ => pure ()
    pure result
  catch error =>
    try c.stop catch _ => pure ()
    try IO.FS.removeFile c.outPath catch _ => pure ()
    throw error

private def jField? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def jArr? (j : Lean.Json) : Option (List Lean.Json) :=
  match j.getArr? with
  | .ok a => some a.toList
  | .error _ => none

private def jNat? (j : Lean.Json) : Option Nat :=
  match j.getInt? with
  | .ok n => if n < 0 then none else some n.toNat
  | .error _ => none

private def capturedString? (j : Lean.Json) (k : String) : Option String :=
  (jField? j k).bind jStr?

private def capturedHeaders (j : Lean.Json) : List (String × String) :=
  match jField? j "headers" with
  | none => []
  | some h =>
      match jArr? h with
      | none => []
      | some items =>
          items.filterMap fun item =>
            match jArr? item with
            | some [k, v] =>
                match jStr? k, jStr? v with
                | some ks, some vs => some (ks, vs)
                | _, _ => none
            | _ => none

private def capturedHeader? (j : Lean.Json) (name : String) : Option String :=
  let lower := name.toLower
  (capturedHeaders j).find? (fun (k, _) => k.toLower == lower) |>.map Prod.snd

private def parseCapturedLines (content : String) : List Lean.Json :=
  content.splitOn "\n" |>.filterMap fun line =>
    let t := line.trimAscii.toString
    if t.isEmpty then none
    else
      match Lean.Json.parse t with
      | .ok j => some j
      | .error _ => none

private def readCapturedTls (path : System.FilePath) : IO (List Lean.Json) := do
  if ← System.FilePath.pathExists path then
    pure (parseCapturedLines (← IO.FS.readFile path))
  else
    pure []

private def awaitCapturedTls (path : System.FilePath) (count : Nat)
    (timeoutMs : Nat := 3000) : IO (List Lean.Json) := do
  let mut waited := 0
  let mut lines ← readCapturedTls path
  while lines.length < count && waited < timeoutMs do
    IO.sleep 10
    waited := waited + 10
    lines ← readCapturedTls path
  pure lines

private def tlsTracesConfig (endpoint certificate : String)
    (extra : List (String × String) := []) : Otel.Config × List Otel.Warning :=
  let env := [
    ("OTEL_TRACES_EXPORTER", "otlp"),
    ("OTEL_EXPORTER_OTLP_ENDPOINT", endpoint),
    ("OTEL_EXPORTER_OTLP_CERTIFICATE", certificate),
    ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json") ] ++ extra
  let parsed := Otel.Config.parse env
  (parsed.config, parsed.warnings)

private def exportEmptyTraces (config : Otel.Config) :
    IO (Except Otel.ExportError Unit) := do
  match Otel.Export.OtlpHttp.tracesExporter config with
  | .error error => pure (.error error)
  | .ok exporter => exporter.export []

private def checkTlsConfigPrecedence (h : Harness) : IO Unit := do
  let ca ← tlsCaPath
  let parsed := Otel.Config.parse [
    ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://localhost:4318"),
    ("OTEL_EXPORTER_OTLP_CERTIFICATE", s!"  {ca}  "),
    ("OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE", "/tmp/traces-ca.pem"),
    ("OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE", "   "),
    ("OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE", "") ]
  checkEq h "TLS0 generic certificate is whitespace-trimmed"
    parsed.config.logs.certificate (some ca)
  checkEq h "TLS0 empty metrics certificate falls back to generic"
    parsed.config.metrics.certificate (some ca)
  checkEq h "TLS0 traces signal-specific certificate overrides generic"
    parsed.config.traces.certificate (some "/tmp/traces-ca.pem")
  checkEq h "TLS0 certificate variables emit no warnings"
    parsed.warnings ([] : List Otel.Warning)
  let blank := Otel.Config.parse [("OTEL_EXPORTER_OTLP_CERTIFICATE", "   ")]
  checkEq h "TLS0 whitespace generic certificate is unset"
    blank.config.traces.certificate (none : Option String)
  checkEq h "TLS0 whitespace certificate emits no warnings"
    blank.warnings ([] : List Otel.Warning)

private def checkTls1 (h : Harness) : IO Unit := do
  let ca ← tlsCaPath
  withTlsCollector "ok" fun c => do
    let endpoint := s!"https://localhost:{c.port.toNat}"
    let (config, warnings) := tlsTracesConfig endpoint ca
    checkEq h "TLS1 parse warnings empty" warnings ([] : List Otel.Warning)
    checkEq h "TLS1 parsed traces certificate is the CA path"
      config.traces.certificate (some ca)
    checkEq h "TLS1 parsed traces endpoint"
      config.traces.endpoint (some s!"{endpoint}/v1/traces")
    check h "TLS1 traces signal enabled" config.traces.enabled
    let result ← runBounded (exportEmptyTraces config) 5000
    check h "TLS1 export settles within bounded wait" result.isSome
    match result with
    | none => pure ()
    | some (Except.error e) =>
        check h "TLS1 export returns ok" false (errText e)
    | some (Except.ok ()) =>
        let lines ← awaitCapturedTls c.outPath 1 3000
        checkEq h "TLS1 collector recorded exactly one request" lines.length 1
        match lines with
        | [req] =>
            checkEq h "TLS1 request method is POST" (capturedString? req "method") (some "POST")
            checkEq h "TLS1 request path is /v1/traces"
              (capturedString? req "path") (some "/v1/traces")
            checkEq h "TLS1 request Host header is localhost:<port>"
              (capturedHeader? req "Host") (some s!"localhost:{c.port.toNat}")
            checkEq h "TLS1 request Content-Type is application/json"
              (capturedHeader? req "Content-Type") (some "application/json")
            let body? := capturedString? req "body"
            let bodyOk := match body? with
              | some body =>
                  match Lean.Json.parse body with
                  | .ok j => (jField? j "resourceSpans").isSome
                  | .error _ => false
              | none => false
            check h "TLS1 request body is OTLP JSON carrying resourceSpans" bodyOk
            let bytes? := (jField? req "bodyBytes").bind jNat?
            check h "TLS1 recorded body byte count matches body UTF-8 size"
              (bytes? == body?.map (fun b => b.toUTF8.size))
        | _ => pure ()

private def checkTls2 (h : Harness) : IO Unit := do
  let ca ← tlsCaPath
  withTlsCollector "ok" fun c => do
    let mismatchEndpoint := s!"https://127.0.0.1:{c.port.toNat}"
    let (mismatchConfig, _) := tlsTracesConfig mismatchEndpoint ca
    let mismatchResult ← runBounded (exportEmptyTraces mismatchConfig) 5000
    check h "TLS2 mismatch export settles within bounded wait" mismatchResult.isSome
    match mismatchResult with
    | none => pure ()
    | some (Except.ok ()) =>
        check h "TLS2 mismatch is refused by hostname verification" false
          "export succeeded against a certificate naming only localhost"
    | some (Except.error e) =>
        checkEq h "TLS2 mismatch error operation is export" e.operation "export"
        checkEq h "TLS2 mismatch error has no status" e.status (none : Option Nat)
        let msgLower := e.message.toLower
        let detLower := e.details.toLower
        check h "TLS2 mismatch error names a TLS/verification failure"
          (e.message.contains "TLS" || e.details.contains "TLS" ||
            msgLower.contains "tls" || msgLower.contains "verif" ||
            detLower.contains "verif")
          s!"message '{e.message}', details '{e.details}'"
        check h "TLS2 mismatch error names the hostname failure"
          (msgLower.contains "hostname" || detLower.contains "hostname" ||
            msgLower.contains "verification" || detLower.contains "verification")
          s!"message '{e.message}', details '{e.details}'"
    let beforeControl ← readCapturedTls c.outPath
    checkEq h "TLS2 mismatch row records zero requests" beforeControl.length 0
    let trustedEndpoint := s!"https://localhost:{c.port.toNat}"
    let (trustedConfig, _) := tlsTracesConfig trustedEndpoint ca
    let trustedResult ← runBounded (exportEmptyTraces trustedConfig) 5000
    check h "TLS2 trusted control export settles within bounded wait" trustedResult.isSome
    match trustedResult with
    | none => pure ()
    | some (Except.error e) =>
        check h "TLS2 trusted control export returns ok" false (errText e)
    | some (Except.ok ()) =>
        let lines ← awaitCapturedTls c.outPath 1 3000
        checkEq h "TLS2 trusted control records exactly one request" lines.length 1
        check h "TLS2 no recorded request used the mismatched 127.0.0.1 host"
          (lines.all fun req =>
            capturedHeader? req "Host" != some s!"127.0.0.1:{c.port.toNat}")
        match lines with
        | [req] =>
            checkEq h "TLS2 trusted request path is /v1/traces"
              (capturedString? req "path") (some "/v1/traces")
            checkEq h "TLS2 trusted request Host header is localhost:<port>"
              (capturedHeader? req "Host") (some s!"localhost:{c.port.toNat}")
        | _ => pure ()

private def checkTls3 (h : Harness) : IO Unit := do
  let ca ← tlsCaPath
  withTlsCollector "stall" fun c => do
    let endpoint := s!"https://localhost:{c.port.toNat}"
    let (config, warnings) :=
      tlsTracesConfig endpoint ca [("OTEL_EXPORTER_OTLP_TIMEOUT", "150")]
    checkEq h "TLS3 parse warnings empty" warnings ([] : List Otel.Warning)
    checkEq h "TLS3 parsed traces timeoutMs is 150" config.traces.timeoutMs 150
    checkEq h "TLS3 parsed traces certificate is the CA path"
      config.traces.certificate (some ca)
    let result ← runBounded (exportEmptyTraces config) 5000
    check h "TLS3 stalled export settles within bounded wait" result.isSome
    match result with
    | none => pure ()
    | some (Except.ok ()) =>
        check h "TLS3 stalled TLS peer yields timeout error" false "export succeeded"
    | some (Except.error e) =>
        checkEq h "TLS3 timeout error operation is export" e.operation "export"
        checkEq h "TLS3 timeout error has no status" e.status (none : Option Nat)
        let msgLower := e.message.toLower
        check h "TLS3 timeout error message names timed out"
          (msgLower.contains "timed out" || msgLower.contains "timeout" ||
            e.details.contains "deadlineExpired")
          s!"message '{e.message}', details '{e.details}'"

private def checkTls4 (h : Harness) : IO Unit := do
  let ca ← tlsCaPath
  withTlsCollector "ok" fun cOk => do
    withTlsCollector "status503" fun c503 => do
      let (config503, warnings503) :=
        tlsTracesConfig s!"https://localhost:{c503.port.toNat}" ca
      checkEq h "TLS4 503 parse warnings empty" warnings503 ([] : List Otel.Warning)
      let result503 ← runBounded (exportEmptyTraces config503) 5000
      check h "TLS4 503 export settles within bounded wait" result503.isSome
      match result503 with
      | none => pure ()
      | some (Except.ok ()) =>
          check h "TLS4 non-2xx over TLS yields export error" false "export succeeded"
      | some (Except.error e) =>
          checkEq h "TLS4 503 error operation is export" e.operation "export"
          checkEq h "TLS4 503 error status is 503" e.status (some 503)
          check h "TLS4 503 error message names HTTP 503"
            (e.message.contains "503") s!"message was '{e.message}'"
          checkEq h "TLS4 503 error details are the response body" e.details "busy"
      let (configOk, _) := tlsTracesConfig s!"https://localhost:{cOk.port.toNat}" ca
      let resultOk ← runBounded (exportEmptyTraces configOk) 5000
      check h "TLS4 affirmative 200 control settles within bounded wait" resultOk.isSome
      match resultOk with
      | none => pure ()
      | some (Except.error e) =>
          check h "TLS4 affirmative 200 control returns ok" false (errText e)
      | some (Except.ok ()) =>
          let lines ← awaitCapturedTls cOk.outPath 1 3000
          checkEq h "TLS4 affirmative 200 control records one request" lines.length 1
          match lines with
          | [req] =>
              checkEq h "TLS4 affirmative 200 control path is /v1/traces"
                (capturedString? req "path") (some "/v1/traces")
          | _ => pure ()

private def checkPhTls (h : Harness) : IO Unit := do
  checkTlsConfigPrecedence h
  checkTls1 h
  checkTls2 h
  checkTls3 h
  checkTls4 h

def checkOtlpHttp (h : Harness) : IO Unit := do
  checkPh1 h
  checkPh2 h
  checkPh3 h
  checkPh4 h
  checkPh5 h
  checkPh6 h
  checkPc2 h
  checkPc3 h
  checkPhTls h

end OtelTest
