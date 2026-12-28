import Lean
import Otel.Config
import Otel.Export.OtlpHttp
import Otel.Export

namespace TlsLoopback

structure Checks where
  fails : IO.Ref Nat

def mkChecks : IO Checks := do
  pure { fails := ← IO.mkRef 0 }

def report (h : Checks) (desc : String) (ok : Bool) (detail : String := "") : IO Unit := do
  if ok then
    IO.println s!"PASS {desc}"
  else
    h.fails.modify (· + 1)
    IO.println s!"FAIL {desc}: {detail}"

private def check (h : Checks) (desc : String) (ok : Bool) (detail : String := "") : IO Unit :=
  report h desc ok detail

private def checkEq {α : Type} [BEq α] [Repr α] (h : Checks) (desc : String)
    (actual expected : α) : IO Unit :=
  report h desc (actual == expected) s!"expected {repr expected}, observed {repr actual}"

private abbrev TlsCollectorChild := IO.Process.Child
  { stdin := .piped, stdout := .piped, stderr := .inherit }

private structure TlsCollector where
  child : TlsCollectorChild
  port : UInt16
  outPath : System.FilePath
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

private def runBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option (Except IO.Error α)) := do
  let t ← IO.asTask act
  awaitTask t timeoutMs

private def runBoundedOpt {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  match ← runBounded act timeoutMs with
  | some (Except.ok a) => pure (some a)
  | _ => pure none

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

private def requireFixture (path : String) : IO Unit := do
  if !(← System.FilePath.pathExists path) then
    throw (IO.userError s!"missing fixture input: {path}")

private def abortTlsStart {α : Type} (child : TlsCollectorChild) (outPath : System.FilePath)
    (message : String) : IO α := do
  try child.kill catch _ => pure ()
  let _ ← runBoundedOpt child.wait 2000
  try IO.FS.removeFile outPath catch _ => pure ()
  throw (IO.userError message)

private def startTlsCollector (mode : String) : IO TlsCollector := do
  requireFixture "tests/http/tls_collector.py"
  requireFixture "tests/http/certs/server.crt"
  requireFixture "tests/http/certs/server.key"
  let (outHandle, outPath) ← IO.FS.createTempFile
  outHandle.flush
  let child : TlsCollectorChild ← IO.Process.spawn {
    cmd := "python3"
    args := #["-B", "tests/http/tls_collector.py",
      "--cert", "tests/http/certs/server.crt",
      "--key", "tests/http/certs/server.key",
      "--mode", mode,
      "--out", outPath.toString,
      "--watch-stdin"]
    stdin := .piped
    stdout := .piped
    stderr := .inherit }
  match ← runBoundedOpt child.stdout.getLine 5000 with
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
              let _ ← runBoundedOpt child.wait 3000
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

private def errText (e : Otel.ExportError) : String :=
  s!"operation={e.operation} status={repr e.status} message='{e.message}' details='{e.details}'"

private def exportError? {α : Type} (result : Option (Except IO.Error (Except Otel.ExportError α))) :
    Option Otel.ExportError :=
  match result with
  | some (.ok (.error e)) => some e
  | _ => none

private def exportFieldCheck (h : Checks) (desc : String) (err? : Option Otel.ExportError)
    (field : Otel.ExportError → String) (expected : String) : IO Unit :=
  match err? with
  | some e => checkEq h desc (field e) expected
  | none => report h desc false "export did not return a structured error"

private def exportStatusCheck (h : Checks) (desc : String) (err? : Option Otel.ExportError)
    (expected : Option Nat) : IO Unit :=
  match err? with
  | some e => checkEq h desc e.status expected
  | none => report h desc false "export did not return a structured error"

private def recordMissing : String := "no captured request record"

private def checkMethod (h : Checks) (label : String) (req? : Option Lean.Json) (expected : String) :
    IO Unit :=
  match req? with
  | some req => checkEq h s!"{label} method is {expected}" (capturedString? req "method") (some expected)
  | none => report h s!"{label} method is {expected}" false recordMissing

private def checkPath (h : Checks) (label : String) (req? : Option Lean.Json) (expected : String) :
    IO Unit :=
  match req? with
  | some req => checkEq h s!"{label} path is {expected}" (capturedString? req "path") (some expected)
  | none => report h s!"{label} path is {expected}" false recordMissing

private def checkHost (h : Checks) (label : String) (req? : Option Lean.Json) (expected : String) :
    IO Unit :=
  match req? with
  | some req => checkEq h s!"{label} Host header is {expected}" (capturedHeader? req "Host") (some expected)
  | none => report h s!"{label} Host header is {expected}" false recordMissing

private def checkContentType (h : Checks) (label : String) (req? : Option Lean.Json)
    (expected : String) : IO Unit :=
  match req? with
  | some req =>
      checkEq h s!"{label} Content-Type is {expected}"
        (capturedHeader? req "Content-Type") (some expected)
  | none => report h s!"{label} Content-Type is {expected}" false recordMissing

private def checkTls1 (h : Checks) : IO Unit := do
  withTlsCollector "ok" fun c => do
    let ca := "tests/http/certs/ca.pem"
    let port := c.port.toNat
    let endpoint := s!"https://localhost:{port}"
    let (config, warnings) := tlsTracesConfig endpoint ca
    checkEq h "TLS1 parse reports no warnings" warnings ([] : List Otel.Warning)
    checkEq h "TLS1 traces endpoint is https://localhost:<port>/v1/traces"
      config.traces.endpoint (some s!"{endpoint}/v1/traces")
    check h "TLS1 traces signal is enabled" config.traces.enabled
    let result ← runBounded (exportEmptyTraces config) 5000
    check h "TLS1 export settles within 5000 ms watchdog" result.isSome
    match result with
    | none => pure ()
    | some (.error e) =>
        check h "TLS1 export returns ok" false s!"export threw: {e}"
    | some (.ok (.error e)) =>
        check h "TLS1 export returns ok" false (errText e)
    | some (.ok (.ok ())) =>
        check h "TLS1 export returns ok" true
    let lines ← awaitCapturedTls c.outPath 1 3000
    checkEq h "TLS1 collector recorded exactly one request" lines.length 1
    let req? := match lines with
      | [req] => some req
      | _ => none
    checkMethod h "TLS1 request" req? "POST"
    checkPath h "TLS1 request" req? "/v1/traces"
    checkHost h "TLS1 request" req? s!"localhost:{port}"
    checkContentType h "TLS1 request" req? "application/json"
    match req? with
    | some req =>
        let body? := capturedString? req "body"
        let bodyOk := match body? with
          | some body =>
              match Lean.Json.parse body with
              | .ok j => (jField? j "resourceSpans").isSome
              | .error _ => false
          | none => false
        check h "TLS1 request body parses as JSON with resourceSpans" bodyOk
        let bytes? := (jField? req "bodyBytes").bind jNat?
        check h "TLS1 recorded bodyBytes equals UTF-8 byte length of body"
          (bytes? == body?.map (fun b => b.toUTF8.size))
          s!"bodyBytes={repr bytes?}, body UTF-8 size={repr (body?.map (fun b => b.toUTF8.size))}"
    | none =>
        report h "TLS1 request body parses as JSON with resourceSpans" false recordMissing
        report h "TLS1 recorded bodyBytes equals UTF-8 byte length of body" false recordMissing

private def checkTls2 (h : Checks) : IO Unit := do
  withTlsCollector "ok" fun c => do
    let ca := "tests/http/certs/ca.pem"
    let port := c.port.toNat
    let mismatchEndpoint := s!"https://127.0.0.1:{port}"
    let (mismatchConfig, _) := tlsTracesConfig mismatchEndpoint ca
    let mismatchResult ← runBounded (exportEmptyTraces mismatchConfig) 5000
    check h "TLS2 mismatch export settles within 5000 ms watchdog" mismatchResult.isSome
    check h "TLS2 mismatch export returns a structured error"
      (exportError? mismatchResult).isSome
      (match mismatchResult with
       | some (.ok (.ok ())) => "export succeeded against a certificate naming only localhost"
       | some (.error e) => s!"export threw: {e}"
       | some (.ok (.error e)) => errText e
       | none => "export did not settle within the watchdog")
    let mismatchErr? := exportError? mismatchResult
    exportFieldCheck h "TLS2 mismatch error operation is export" mismatchErr?
      (fun e => e.operation) "export"
    exportStatusCheck h "TLS2 mismatch error has no status" mismatchErr? none
    match mismatchErr? with
    | some e =>
        let msgLower := e.message.toLower
        let detLower := e.details.toLower
        check h "TLS2 mismatch error message/details name a TLS/verification failure"
          (e.message.contains "TLS" || e.details.contains "TLS" ||
            msgLower.contains "tls" || msgLower.contains "verif" ||
            detLower.contains "verif")
          s!"message '{e.message}', details '{e.details}'"
        check h "TLS2 mismatch error message/details name the hostname failure"
          (msgLower.contains "hostname" || detLower.contains "hostname" ||
            msgLower.contains "verification" || detLower.contains "verification")
          s!"message '{e.message}', details '{e.details}'"
    | none =>
        report h "TLS2 mismatch error message/details name a TLS/verification failure"
          false "export did not return a structured error"
        report h "TLS2 mismatch error message/details name the hostname failure"
          false "export did not return a structured error"
    let beforeControl ← readCapturedTls c.outPath
    checkEq h "TLS2 mismatch row records zero requests" beforeControl.length 0
    let trustedEndpoint := s!"https://localhost:{port}"
    let (trustedConfig, _) := tlsTracesConfig trustedEndpoint ca
    let trustedResult ← runBounded (exportEmptyTraces trustedConfig) 5000
    check h "TLS2 trusted control export settles within 5000 ms watchdog" trustedResult.isSome
    match trustedResult with
    | none => pure ()
    | some (.error e) =>
        check h "TLS2 trusted control export returns ok" false s!"export threw: {e}"
    | some (.ok (.error e)) =>
        check h "TLS2 trusted control export returns ok" false (errText e)
    | some (.ok (.ok ())) =>
        check h "TLS2 trusted control export returns ok" true
    let lines ← awaitCapturedTls c.outPath 1 3000
    checkEq h "TLS2 trusted control collector records exactly one request" lines.length 1
    let req? := match lines with
      | [req] => some req
      | _ => none
    checkPath h "TLS2 trusted request" req? "/v1/traces"
    checkHost h "TLS2 trusted request" req? s!"localhost:{port}"
    check h "TLS2 no recorded request used the mismatched 127.0.0.1 Host"
      (lines.all fun req =>
        capturedHeader? req "Host" != some s!"127.0.0.1:{port}")

private def checkTls3 (h : Checks) : IO Unit := do
  withTlsCollector "stall" fun c => do
    let ca := "tests/http/certs/ca.pem"
    let endpoint := s!"https://localhost:{c.port.toNat}"
    let (config, warnings) :=
      tlsTracesConfig endpoint ca [("OTEL_EXPORTER_OTLP_TIMEOUT", "150")]
    checkEq h "TLS3 parse reports no warnings" warnings ([] : List Otel.Warning)
    checkEq h "TLS3 parsed traces timeoutMs is 150" config.traces.timeoutMs 150
    let result ← runBounded (exportEmptyTraces config) 5000
    check h "TLS3 stalled export settles within 5000 ms watchdog" result.isSome
    check h "TLS3 stalled TLS peer yields a structured error"
      (exportError? result).isSome
      (match result with
       | some (.ok (.ok ())) => "export succeeded"
       | some (.error e) => s!"export threw: {e}"
       | some (.ok (.error e)) => errText e
       | none => "export did not settle within the watchdog")
    let err? := exportError? result
    exportFieldCheck h "TLS3 timeout error operation is export" err?
      (fun e => e.operation) "export"
    exportStatusCheck h "TLS3 timeout error has no status" err? none
    match err? with
    | some e =>
        let msgLower := e.message.toLower
        let detLower := e.details.toLower
        check h "TLS3 timeout error message/details name a timeout/deadline"
          (msgLower.contains "timed out" || msgLower.contains "timeout" ||
            detLower.contains "deadlineExpired" || msgLower.contains "deadline" ||
            detLower.contains "deadline")
          s!"message '{e.message}', details '{e.details}'"
        check h "TLS3 timeout error message/details do not name a TLS/trust failure"
          (!(e.message.contains "TLS" || e.details.contains "TLS" ||
            msgLower.contains "tls" || detLower.contains "tls" ||
            msgLower.contains "verif" || detLower.contains "verif" ||
            msgLower.contains "certificate" || detLower.contains "certificate" ||
            msgLower.contains "trust" || detLower.contains "trust"))
          s!"message '{e.message}', details '{e.details}'"
    | none =>
        report h "TLS3 timeout error message/details name a timeout/deadline"
          false "export did not return a structured error"
        report h "TLS3 timeout error message/details do not name a TLS/trust failure"
          false "export did not return a structured error"

private def checkTls4 (h : Checks) : IO Unit := do
  withTlsCollector "ok" fun cOk => do
    withTlsCollector "status503" fun c503 => do
      let ca := "tests/http/certs/ca.pem"
      let (config503, _) :=
        tlsTracesConfig s!"https://localhost:{c503.port.toNat}" ca
      let result503 ← runBounded (exportEmptyTraces config503) 5000
      check h "TLS4 503 export settles within 5000 ms watchdog" result503.isSome
      check h "TLS4 503 export returns a structured error"
        (exportError? result503).isSome
        (match result503 with
         | some (.ok (.ok ())) => "export succeeded"
         | some (.error e) => s!"export threw: {e}"
         | some (.ok (.error e)) => errText e
         | none => "export did not settle within the watchdog")
      let err? := exportError? result503
      exportFieldCheck h "TLS4 503 error operation is export" err?
        (fun e => e.operation) "export"
      exportStatusCheck h "TLS4 503 error status is 503" err? (some 503)
      match err? with
      | some e =>
          check h "TLS4 503 error message contains HTTP 503"
            (e.message.contains "HTTP 503") s!"message '{e.message}'"
          checkEq h "TLS4 503 error details equal busy" e.details "busy"
      | none =>
          report h "TLS4 503 error message contains HTTP 503" false
            "export did not return a structured error"
          report h "TLS4 503 error details equal busy" false
            "export did not return a structured error"
      let (configOk, _) :=
        tlsTracesConfig s!"https://localhost:{cOk.port.toNat}" ca
      let resultOk ← runBounded (exportEmptyTraces configOk) 5000
      check h "TLS4 affirmative 200 control settles within 5000 ms watchdog" resultOk.isSome
      match resultOk with
      | none => pure ()
      | some (.error e) =>
          check h "TLS4 affirmative 200 control export returns ok" false s!"export threw: {e}"
      | some (.ok (.error e)) =>
          check h "TLS4 affirmative 200 control export returns ok" false (errText e)
      | some (.ok (.ok ())) =>
          check h "TLS4 affirmative 200 control export returns ok" true
      let lines ← awaitCapturedTls cOk.outPath 1 3000
      checkEq h "TLS4 affirmative 200 control collector records exactly one request" lines.length 1
      let req? := match lines with
        | [req] => some req
        | _ => none
      checkPath h "TLS4 affirmative 200 control request" req? "/v1/traces"

private def runScenario (h : Checks) (name : String) : IO Bool := do
  match name with
  | "tls1" => checkTls1 h; pure true
  | "tls2" => checkTls2 h; pure true
  | "tls3" => checkTls3 h; pure true
  | "tls4" => checkTls4 h; pure true
  | _ =>
      report h s!"TLS scenario selector recognizes '{name}'" false
        "expected one of tls1, tls2, tls3, tls4"
      pure false

end TlsLoopback

def main : IO Unit := do
  let h ← TlsLoopback.mkChecks
  match ← IO.getEnv "TLS_SCENARIO" with
  | none =>
      TlsLoopback.report h "TLS scenario selector is set" false "TLS_SCENARIO is not set"
  | some name =>
      let _ ← TlsLoopback.runScenario h name
  let fails ← h.fails.get
  if fails == 0 then
    pure ()
  else
    IO.Process.exit 1
