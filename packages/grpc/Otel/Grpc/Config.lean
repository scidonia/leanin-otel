
import Http.Value

/-!
Package-local OTLP/gRPC environment configuration.

The root `Otel.Config` parses only the HTTP OTLP protocols, so the optional gRPC package carries
its own parser for the same OTLP environment names plus the gRPC/TLS settings. Parsing is pure and
deterministic over an explicit environment list (duplicate keys resolve to the last occurrence);
`fromEnvironment` reads only the recognized variable names. `parse` never performs IO.
-/


namespace Otel.Grpc

/-- Transport security selected by an endpoint scheme. -/
inductive Security where
  | cleartext
  | tls
deriving Repr, BEq, DecidableEq, Inhabited

/-- A validated OTLP/gRPC endpoint: host, effective port (default `4317`), and security. -/
structure Endpoint where
  host : String
  port : Nat := 4317
  security : Security := .cleartext
deriving Repr, BEq, Inhabited

namespace Endpoint

/-- The endpoint's wire scheme (`http` for cleartext h2c, `https` for TLS). -/
def scheme (endpoint : Endpoint) : String :=
  if endpoint.security == .tls then "https" else "http"

/-- The channel authority `host[:port]` (IPv6 hosts bracketed). -/
def authority (endpoint : Endpoint) : String :=
  let host :=
    if endpoint.host.toList.any (fun c => c == ':') then "[" ++ endpoint.host ++ "]"
    else endpoint.host
  s!"{host}:{endpoint.port}"

end Endpoint

/-- Per-signal TLS trust and identity settings. -/
structure TlsSettings where
  certificate : Option String := none
  clientCertificate : Option String := none
  clientKey : Option String := none
  serverName : Option String := none
deriving Repr, BEq, Inhabited

/-- Resolved OTLP/gRPC configuration for one telemetry signal. -/
structure SignalConfig where
  enabled : Bool := false
  protocol : String := "grpc"
  endpoint : Option Endpoint := none
  headers : List (String × String) := []
  timeoutMs : Nat := 10000
  tls : TlsSettings := {}
deriving Repr, BEq, Inhabited

/-- Resolved OTLP/gRPC configuration for all three signals. -/
structure Config where
  sdkDisabled : Bool := false
  traces : SignalConfig := {}
  logs : SignalConfig := {}
  metrics : SignalConfig := {}
deriving Repr, BEq, Inhabited

/-- The category of a configuration warning. -/
inductive WarningCode where
  | invalidBool
  | unsupportedExporter
  | conflictingExporterNone
  | unsupportedProtocol
  | invalidEndpoint
  | invalidDuration
  | invalidHeader
deriving Repr, BEq, Inhabited

/-- One configuration warning, with the variable and offending raw value when applicable. -/
structure Warning where
  code : WarningCode
  «variable» : String
  value : String := ""
  message : String
deriving Repr, BEq, Inhabited

/-- The parsed configuration together with all collected warnings. -/
structure ParseResult where
  config : Config
  warnings : List Warning
deriving Repr, BEq, Inhabited

private def isAsciiWhitespace (c : Char) : Bool :=
  let n := c.toNat
  n == 32 || n == 9 || n == 10 || n == 13 || n == 11 || n == 12

private def dropWhileAsciiWhitespace : List Char → List Char
  | c :: rest => if isAsciiWhitespace c then dropWhileAsciiWhitespace rest else c :: rest
  | [] => []

private def trimAscii (s : String) : String :=
  let chars := s.toList.reverse |> dropWhileAsciiWhitespace |> List.reverse
    |> dropWhileAsciiWhitespace
  String.ofList chars

private def trimmedNonempty? (raw : Option String) : Option String :=
  match raw with
  | none => none
  | some s =>
      let t := trimAscii s
      if t.isEmpty then none else some t

private def envLookup (env : List (String × String)) (key : String) : Option String :=
  env.foldl (fun acc (k, v) => if k == key then some v else acc) none

private def splitFirstChar (target : Char) : List Char → Option (List Char × List Char)
  | [] => none
  | c :: rest =>
      if c == target then some ([], rest)
      else
        match splitFirstChar target rest with
        | none => none
        | some (l, r) => some (c :: l, r)

private def upsertPair (pairs : List (String × String)) (key value : String) :
    List (String × String) :=
  if pairs.any (fun p => p.1 == key) then
    pairs.map (fun p => if p.1 == key then (p.1, value) else p)
  else
    pairs ++ [(key, value)]

private def mergePairs (base overrides : List (String × String)) : List (String × String) :=
  overrides.foldl (fun acc (k, v) => upsertPair acc k v) base

private def hexByteVal (b : UInt8) : Option UInt8 :=
  let n := b.toNat
  if 48 <= n && n <= 57 then some (UInt8.ofNat (n - 48))
  else if 65 <= n && n <= 70 then some (UInt8.ofNat (n - 55))
  else if 97 <= n && n <= 102 then some (UInt8.ofNat (n - 87))
  else none

private def percentDecodeBytesAux : List UInt8 → List UInt8 → List UInt8
  | 37 :: b1 :: b2 :: rest, acc =>
      match hexByteVal b1, hexByteVal b2 with
      | some h, some l =>
          percentDecodeBytesAux rest (UInt8.ofNat (h.toNat * 16 + l.toNat) :: acc)
      | _, _ => percentDecodeBytesAux (b1 :: b2 :: rest) (37 :: acc)
  | b :: rest, acc => percentDecodeBytesAux rest (b :: acc)
  | [], acc => acc.reverse

private def percentDecode (s : String) : String :=
  let bytes := percentDecodeBytesAux s.toUTF8.toList []
  match String.fromUTF8? (ByteArray.mk (Array.mk bytes)) with
  | some decoded => decoded
  | none => s

private def invalidBoolWarning (var value : String) : Warning :=
  { code := .invalidBool
    «variable» := var
    value := value
    message := s!"{var}: invalid boolean '{value}'; using false" }

private def unsupportedExporterWarning (var value : String) : Warning :=
  { code := .unsupportedExporter
    «variable» := var
    value := value
    message := s!"{var}: unsupported exporter '{value}'; ignored" }

private def conflictingExporterNoneWarning (var : String) : Warning :=
  { code := .conflictingExporterNone
    «variable» := var
    value := ""
    message := s!"{var}: 'none' cannot be combined with other exporters; no exporters enabled" }

private def unsupportedProtocolWarning (var value : String) : Warning :=
  { code := .unsupportedProtocol
    «variable» := var
    value := value
    message := s!"{var}: unsupported protocol '{value}'; OTLP disabled (supported: grpc)" }

private def invalidEndpointWarning (var value detail : String) : Warning :=
  { code := .invalidEndpoint
    «variable» := var
    value := value
    message := s!"{var}: invalid endpoint '{value}': {detail}; OTLP disabled" }

private def invalidDurationWarning (var value : String) (fallback : Nat) : Warning :=
  { code := .invalidDuration
    «variable» := var
    value := value
    message := s!"{var}: invalid millisecond duration '{value}'; using {fallback}" }

private def invalidHeaderWarning (var value : String) : Warning :=
  { code := .invalidHeader
    «variable» := var
    value := value
    message := s!"{var}: malformed header entry '{value}'; ignored" }

private def parseBoolVar (var : String) (raw : Option String) : Bool × List Warning :=
  match trimmedNonempty? raw with
  | none => (false, [])
  | some t =>
      let low := t.toLower
      if low == "true" then (true, [])
      else if low == "false" then (false, [])
      else (false, [invalidBoolWarning var t])

/-- Parse one protocol variable; `none` means the variable was unset. -/
private def parseProtocolVar (var : String) (raw : Option String) :
    Option String × List Warning :=
  match trimmedNonempty? raw with
  | none => (none, [])
  | some t =>
      let low := t.toLower
      if low == "grpc" then (some "grpc", [])
      else (some low, [unsupportedProtocolWarning var t])

private def parseHeadersVar (var : String) (raw : Option String) :
    List (String × String) × List Warning :=
  match raw with
  | none => ([], [])
  | some rawValue =>
      (String.splitOn rawValue ",").foldl (init := ([], [])) fun (acc, ws) entry =>
        let t := trimAscii entry
        if t.isEmpty then (acc, ws)
        else
          match splitFirstChar '=' t.toList with
          | none => (acc, ws ++ [invalidHeaderWarning var t])
          | some (kRaw, vRaw) =>
              let k := trimAscii (String.ofList kRaw)
              let v := trimAscii (String.ofList vRaw)
              if k.isEmpty then (acc, ws ++ [invalidHeaderWarning var t])
              else
                let dk := percentDecode k
                let dv := percentDecode v
                (upsertPair acc dk dv, ws)

private def isDigitChar (c : Char) : Bool :=
  let n := c.toNat
  48 <= n && n <= 57

private def digitVal (c : Char) : Nat :=
  c.toNat - 48

private def parseDigitsNat? (cs : List Char) : Option Nat :=
  let rec go : List Char → Nat → Option Nat
    | [], acc => some acc
    | c :: rest, acc =>
        if isDigitChar c then go rest (acc * 10 + digitVal c) else none
  if cs.isEmpty then none else go cs 0

private def parseDecimalNat? (s : String) : Option Nat :=
  parseDigitsNat? s.toList

private def parseNonnegNatVar (var : String) (raw : Option String) (fallback : Nat) :
    Nat × List Warning :=
  match trimmedNonempty? raw with
  | none => (fallback, [])
  | some t =>
      match parseDecimalNat? t with
      | some n => (n, [])
      | none => (fallback, [invalidDurationWarning var t fallback])

private def hasChar (s : String) (c : Char) : Bool :=
  s.toList.any (fun x => x == c)

private def endpointPath (rest : String) : String :=
  match rest.splitOn "/" with
  | [] => ""
  | _ :: parts => "/" ++ String.intercalate "/" parts

private def endpointAuthority (rest : String) : String :=
  match rest.splitOn "/" with
  | [] => rest
  | part :: _ => part

/-- Parse and validate one OTLP/gRPC endpoint URL. -/
private def parseEndpoint (raw : String) : Except String Endpoint := do
  if hasChar raw '?' then throw "query is not allowed"
  if hasChar raw '#' then throw "fragment is not allowed"
  let (scheme, rest) ←
    match raw.splitOn "://" with
    | s :: r =>
        if s.isEmpty then throw "missing scheme (expected http:// or https://)"
        else pure (s.toLower, String.intercalate "://" r)
    | [] => throw "missing scheme (expected http:// or https://)"
  if scheme != "http" && scheme != "https" then
    throw s!"unsupported scheme '{scheme}' (expected http or https)"
  let authority := endpointAuthority rest
  let path := endpointPath rest
  if authority.isEmpty then throw "host is empty"
  if hasChar authority '@' then throw "userinfo is not allowed"
  if path != "" && path != "/" then throw s!"path '{path}' is not allowed"
  match Http.Url.parse? raw with
  | none => throw "invalid URL"
  | some url =>
      if url.host.isEmpty then throw "host is empty"
      let port := url.port.getD 4317
      let security : Security := if scheme == "https" then .tls else .cleartext
      pure { host := url.host.toLower, port := port, security := security }

private def parseEndpointVar (var : String) (raw : Option String) :
    Option Endpoint × List Warning :=
  match trimmedNonempty? raw with
  | none => (none, [])
  | some t =>
      match parseEndpoint t with
      | .ok endpoint => (some endpoint, [])
      | .error detail => (none, [invalidEndpointWarning var t detail])

private def parseEndpointToken? : String → Option Bool
  | "otlp" => some true
  | "none" => some false
  | _ => none

private def parseExportersVar (var : String) (raw : Option String)
    (endpoint : Option Endpoint) : Bool × List Warning :=
  match trimmedNonempty? raw with
  | none => (endpoint.isSome, [])
  | some _ =>
      let trimmedRaw := trimAscii (raw.getD "")
      if trimmedRaw.isEmpty then
        (endpoint.isSome, [])
      else
        let (otlp, sawNone, sawOther, ws) :=
          (String.splitOn trimmedRaw ",").foldl (init := (false, false, false, []))
            fun (otlp, sawNone, sawOther, ws) entry =>
              let t := trimAscii entry
              if t.isEmpty then (otlp, sawNone, sawOther, ws)
              else
                let low := t.toLower
                match parseEndpointToken? low with
                | none => (otlp, sawNone, sawOther, ws ++ [unsupportedExporterWarning var t])
                | some true => (true, sawNone, true, ws)
                | some false => (otlp, true, sawOther, ws)
        if sawNone then
          let ws' := if sawOther then ws ++ [conflictingExporterNoneWarning var] else ws
          (false, ws')
        else
          (otlp, ws)

private def resolveTlsField (specific generic : Option String) : Option String :=
  match specific with
  | some value => some value
  | none => generic

private def parseTlsSettings (get : String → Option String) (signalPrefix : String) :
    TlsSettings :=
  let genericCertificate := trimmedNonempty? (get "OTEL_EXPORTER_OTLP_CERTIFICATE")
  let genericClientCertificate :=
    trimmedNonempty? (get "OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE")
  let genericClientKey := trimmedNonempty? (get "OTEL_EXPORTER_OTLP_CLIENT_KEY")
  let genericServerName := trimmedNonempty? (get "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME")
  {
    certificate := resolveTlsField
      (trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{signalPrefix}CERTIFICATE"))
      genericCertificate
    clientCertificate := resolveTlsField
      (trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{signalPrefix}CLIENT_CERTIFICATE"))
      genericClientCertificate
    clientKey := resolveTlsField
      (trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{signalPrefix}CLIENT_KEY"))
      genericClientKey
    serverName := resolveTlsField
      (trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{signalPrefix}TLS_SERVER_NAME"))
      genericServerName }

private structure SignalNames where
  varPrefix : String
  exporterVar : String
  protocolVar : String
  headersVar : String
  timeoutVar : String
  endpointVar : String
deriving Repr

private def tracesNames : SignalNames :=
  { varPrefix := "TRACES_", exporterVar := "OTEL_TRACES_EXPORTER",
    protocolVar := "OTEL_EXPORTER_OTLP_TRACES_PROTOCOL",
    headersVar := "OTEL_EXPORTER_OTLP_TRACES_HEADERS",
    timeoutVar := "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT",
    endpointVar := "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" }

private def logsNames : SignalNames :=
  { varPrefix := "LOGS_", exporterVar := "OTEL_LOGS_EXPORTER",
    protocolVar := "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL",
    headersVar := "OTEL_EXPORTER_OTLP_LOGS_HEADERS",
    timeoutVar := "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT",
    endpointVar := "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" }

private def metricsNames : SignalNames :=
  { varPrefix := "METRICS_", exporterVar := "OTEL_METRICS_EXPORTER",
    protocolVar := "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL",
    headersVar := "OTEL_EXPORTER_OTLP_METRICS_HEADERS",
    timeoutVar := "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT",
    endpointVar := "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT" }

private def defaultEndpoint : Endpoint :=
  { host := "localhost", port := 4317, security := .cleartext }

namespace Config

/-- Parse a deterministic environment list; duplicate keys resolve to the last occurrence. -/
def parse (env : List (String × String)) : ParseResult :=
  let get := envLookup env
  let (sdkDisabled, wSdk) := parseBoolVar "OTEL_SDK_DISABLED" (get "OTEL_SDK_DISABLED")
  -- Protocols
  let (protoGenericOpt, wProtoGeneric) :=
    parseProtocolVar "OTEL_EXPORTER_OTLP_PROTOCOL" (get "OTEL_EXPORTER_OTLP_PROTOCOL")
  let protoGeneric := protoGenericOpt.getD "grpc"
  let (protoTracesOpt, wProtoTraces) :=
    parseProtocolVar "OTEL_EXPORTER_OTLP_TRACES_PROTOCOL"
      (get "OTEL_EXPORTER_OTLP_TRACES_PROTOCOL")
  let (protoLogsOpt, wProtoLogs) :=
    parseProtocolVar "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL"
      (get "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL")
  let (protoMetricsOpt, wProtoMetrics) :=
    parseProtocolVar "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL"
      (get "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL")
  let protoTraces := protoTracesOpt.getD protoGeneric
  let protoLogs := protoLogsOpt.getD protoGeneric
  let protoMetrics := protoMetricsOpt.getD protoGeneric
  -- Headers
  let (headersGeneric, wHeadersGeneric) :=
    parseHeadersVar "OTEL_EXPORTER_OTLP_HEADERS" (get "OTEL_EXPORTER_OTLP_HEADERS")
  let (headersTracesSpec, wHeadersTraces) :=
    parseHeadersVar "OTEL_EXPORTER_OTLP_TRACES_HEADERS"
      (get "OTEL_EXPORTER_OTLP_TRACES_HEADERS")
  let (headersLogsSpec, wHeadersLogs) :=
    parseHeadersVar "OTEL_EXPORTER_OTLP_LOGS_HEADERS"
      (get "OTEL_EXPORTER_OTLP_LOGS_HEADERS")
  let (headersMetricsSpec, wHeadersMetrics) :=
    parseHeadersVar "OTEL_EXPORTER_OTLP_METRICS_HEADERS"
      (get "OTEL_EXPORTER_OTLP_METRICS_HEADERS")
  -- Timeouts
  let (timeoutGeneric, wTimeoutGeneric) :=
    parseNonnegNatVar "OTEL_EXPORTER_OTLP_TIMEOUT" (get "OTEL_EXPORTER_OTLP_TIMEOUT") 10000
  let (timeoutTraces, wTimeoutTraces) :=
    parseNonnegNatVar "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT"
      (get "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT") timeoutGeneric
  let (timeoutLogs, wTimeoutLogs) :=
    parseNonnegNatVar "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT"
      (get "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT") timeoutGeneric
  let (timeoutMetrics, wTimeoutMetrics) :=
    parseNonnegNatVar "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT"
      (get "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT") timeoutGeneric
  -- Endpoints
  let genericRaw := get "OTEL_EXPORTER_OTLP_ENDPOINT"
  let (genericEndpoint, wEndpointGeneric) :=
    parseEndpointVar "OTEL_EXPORTER_OTLP_ENDPOINT" genericRaw
  let (endpointTraces, wEndpointTraces) :=
    match trimmedNonempty? (get tracesNames.endpointVar) with
    | some _ => parseEndpointVar tracesNames.endpointVar (get tracesNames.endpointVar)
    | none => (genericEndpoint, [])
  let (endpointLogs, wEndpointLogs) :=
    match trimmedNonempty? (get logsNames.endpointVar) with
    | some _ => parseEndpointVar logsNames.endpointVar (get logsNames.endpointVar)
    | none => (genericEndpoint, [])
  let (endpointMetrics, wEndpointMetrics) :=
    match trimmedNonempty? (get metricsNames.endpointVar) with
    | some _ => parseEndpointVar metricsNames.endpointVar (get metricsNames.endpointVar)
    | none => (genericEndpoint, [])
  let genericEndpointPresent := (trimmedNonempty? genericRaw).isSome
  -- Exporters and shared transport resolution for one signal.
  let resolveSignal (names : SignalNames) (protocol : String) (endpoint : Option Endpoint)
      (genericPresent : Bool) (endpointVarPresent : Bool) : SignalConfig × List Warning :=
    let (otlpRequested, wExporters) :=
      parseExportersVar names.exporterVar (get names.exporterVar) endpoint
    let protocolOk := protocol == "grpc"
    let (endpoint', endpointOk) :=
      if !otlpRequested then
        (endpoint, endpoint.isSome)
      else if !protocolOk then
        (endpoint, false)
      else if endpoint.isSome then
        (endpoint, true)
      else if !genericPresent && !endpointVarPresent then
        (some defaultEndpoint, true)
      else
        (none, false)
    let enabled := !sdkDisabled && otlpRequested && protocolOk && endpointOk
    let headers :=
      match names.varPrefix with
      | "TRACES_" => mergePairs headersGeneric headersTracesSpec
      | "LOGS_" => mergePairs headersGeneric headersLogsSpec
      | _ => mergePairs headersGeneric headersMetricsSpec
    let timeout :=
      match names.varPrefix with
      | "TRACES_" => timeoutTraces
      | "LOGS_" => timeoutLogs
      | _ => timeoutMetrics
    let tls := parseTlsSettings get names.varPrefix
    ({ enabled := enabled
       protocol := protocol
       endpoint := if otlpRequested then endpoint' else endpoint
       headers := headers
       timeoutMs := timeout
       tls := tls }, wExporters)
  let tracesEndpointVarPresent := (trimmedNonempty? (get tracesNames.endpointVar)).isSome
  let logsEndpointVarPresent := (trimmedNonempty? (get logsNames.endpointVar)).isSome
  let metricsEndpointVarPresent := (trimmedNonempty? (get metricsNames.endpointVar)).isSome
  let (traces, wExportersTraces) :=
    resolveSignal tracesNames protoTraces endpointTraces genericEndpointPresent
      tracesEndpointVarPresent
  let (logs, wExportersLogs) :=
    resolveSignal logsNames protoLogs endpointLogs genericEndpointPresent
      logsEndpointVarPresent
  let (metrics, wExportersMetrics) :=
    resolveSignal metricsNames protoMetrics endpointMetrics genericEndpointPresent
      metricsEndpointVarPresent
  let config : Config :=
    { sdkDisabled := sdkDisabled, traces := traces, logs := logs, metrics := metrics }
  let warnings :=
    wSdk
    ++ wProtoGeneric ++ wProtoTraces ++ wProtoLogs ++ wProtoMetrics
    ++ wHeadersGeneric ++ wHeadersTraces ++ wHeadersLogs ++ wHeadersMetrics
    ++ wTimeoutGeneric ++ wTimeoutTraces ++ wTimeoutLogs ++ wTimeoutMetrics
    ++ wEndpointGeneric ++ wEndpointTraces ++ wEndpointLogs ++ wEndpointMetrics
    ++ wExportersTraces ++ wExportersLogs ++ wExportersMetrics
  { config := config, warnings := warnings }

/-- Read the recognized environment variables through the process environment. -/
def fromEnvironment : IO ParseResult := do
  let names : List String :=
    [ "OTEL_SDK_DISABLED"
    , "OTEL_EXPORTER_OTLP_PROTOCOL"
    , "OTEL_EXPORTER_OTLP_TRACES_PROTOCOL"
    , "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL"
    , "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL"
    , "OTEL_EXPORTER_OTLP_HEADERS"
    , "OTEL_EXPORTER_OTLP_TRACES_HEADERS"
    , "OTEL_EXPORTER_OTLP_LOGS_HEADERS"
    , "OTEL_EXPORTER_OTLP_METRICS_HEADERS"
    , "OTEL_EXPORTER_OTLP_TIMEOUT"
    , "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT"
    , "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT"
    , "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT"
    , "OTEL_EXPORTER_OTLP_ENDPOINT"
    , "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"
    , "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT"
    , "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"
    , "OTEL_TRACES_EXPORTER"
    , "OTEL_LOGS_EXPORTER"
    , "OTEL_METRICS_EXPORTER"
    , "OTEL_EXPORTER_OTLP_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_TRACES_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_TRACES_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_LOGS_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_LOGS_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_LOGS_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_METRICS_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_METRICS_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_METRICS_TLS_SERVER_NAME" ]
  let mut env : List (String × String) := []
  for name in names do
    match (← IO.getEnv name) with
    | some value => env := env ++ [(name, value)]
    | none => pure ()
  pure (parse env)

end Config

end Otel.Grpc

