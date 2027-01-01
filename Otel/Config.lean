module

public import Otel.Value
public import Otel.Conventions
public import Otel.Log

public section

namespace Otel

/-- A requested or resolved exporter family. `none` is only a parsed vocabulary token. -/
inductive ExporterKind where
  | none
  | otlp
  | console
  | flat
  | file
  deriving Repr, BEq, Inhabited

/-- An effective OTLP wire protocol. -/
inductive Protocol where
  | httpJson
  | httpProtobuf
  | grpc
  | unsupported (name : String)
  deriving Repr, BEq, Inhabited

/-- Wire-name token for a protocol; named protocols use their environment spelling. -/
def Protocol.name : Protocol → String
  | .httpJson => "http/json"
  | .httpProtobuf => "http/protobuf"
  | .grpc => "grpc"
  | .unsupported name => name

/-- A trace sampling policy. -/
inductive Sampler where
  | alwaysOn
  | alwaysOff
  | traceIdRatio (ratio : Float)
  deriving Repr, BEq, Inhabited

/-- The console exporter's output format. -/
inductive ConsoleFormat where
  | pretty
  | otlp
  | flat
  deriving Repr, BEq, Inhabited

/-- The category of a configuration warning. -/
inductive WarningCode where
  | invalidBool
  | unsupportedExporter
  | conflictingExporterNone
  | unsupportedProtocol
  | missingOtlpEndpoint
  | invalidDuration
  | invalidNumber
  | invalidHeader
  | invalidResourceAttribute
  | unsupportedSampler
  | invalidSamplerArg
  | unsupportedConsoleFormat
  deriving Repr, BEq, Inhabited

/-- One configuration warning, with the variable and offending raw value when applicable. -/
structure Warning where
  code : WarningCode
  «variable» : String
  value : String := ""
  message : String
  deriving Repr, BEq, Inhabited

/-- Resolved configuration for one telemetry signal. -/
structure SignalConfig where
  exporters : List ExporterKind := []
  endpoint : Option String := none
  protocol : Protocol := .httpJson
  headers : List (String × String) := []
  timeoutMs : Nat := 10000
  /-- Optional PEM CA file path for HTTPS export certificate verification, from
  `OTEL_EXPORTER_OTLP_CERTIFICATE` or the per-signal `_TRACES_` / `_LOGS_` / `_METRICS_`
  variable; `none` uses the platform trust store. -/
  certificate : Option String := none
  /-- Optional PEM client certificate file path for mutual TLS, from
  `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE` or the matching per-signal variable. -/
  clientCertificate : Option String := none
  /-- Optional PEM client private key file path for mutual TLS, from
  `OTEL_EXPORTER_OTLP_CLIENT_KEY` or the matching per-signal variable. -/
  clientKey : Option String := none
  /-- Optional TLS server name override, from `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME` or
  the matching per-signal variable. -/
  serverName : Option String := none
  enabled : Bool := false
  deriving Repr, BEq, Inhabited

/-- Batch processor settings. -/
structure BatchConfig where
  maxQueueSize : Nat := 2048
  maxExportBatchSize : Nat := 512
  scheduleDelayMs : Nat := 5000
  /-- Maximum duration in milliseconds for one trace/log batch export attempt, from
  `OTEL_BSP_EXPORT_TIMEOUT`; `0` disables the deadline. -/
  exportTimeoutMs : Nat := 30000
  deriving Repr, BEq, Inhabited

/-- Console exporter settings. -/
structure ConsoleConfig where
  format : ConsoleFormat := .pretty
  deriving Repr, BEq, Inhabited

/-- File exporter settings. -/
structure FileConfig where
  path : String := ""
  maxSizeBytes : Nat := 10_000_000
  maxSegments : Nat := 5
  deriving Repr, BEq, Inhabited

/-- A built-in programmatic log sink kind. -/
inductive LogSinkKind where
  | stdout
  | stderr
  | file
  | otlp
  deriving Repr, BEq, Inhabited

/-- Programmatic configuration for one built-in log sink.

`format` left as `none` selects the kind's default (`.pretty` for stdout/stderr, `.flat` for
file, `.otlp` for OTLP). `file` with an empty path falls back to `Config.file`; `otlp` whose
endpoint is absent or empty falls back to `Config.logs` with the signal enabled. -/
structure LogSinkConfig where
  kind : LogSinkKind
  enabled : Bool := true
  minSeverity : Severity := .unspecified
  format : Option ConsoleFormat := none
  delivery : SinkDelivery := .async
  file : FileConfig := {}
  otlp : SignalConfig := {}
  deriving Repr, BEq, Inhabited

/-- The fully resolved environment configuration. -/
structure Config where
  sdkDisabled : Bool := false
  traces : SignalConfig := {}
  logs : SignalConfig := {}
  metrics : SignalConfig := {}
  batch : BatchConfig := {}
  metricExportIntervalMs : Nat := 60000
  /-- Maximum duration in milliseconds for one metric collection or export attempt, from
  `OTEL_METRIC_EXPORT_TIMEOUT`; `0` disables the deadline. -/
  metricExportTimeoutMs : Nat := 30000
  sampler : Sampler := .alwaysOn
  console : ConsoleConfig := {}
  file : FileConfig := {}
  serviceName : Option String := none
  resourceAttributes : Attributes := []
  logSinks : List LogSinkConfig := []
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
    message := s!"{var}: unsupported protocol '{value}'; OTLP disabled (supported: grpc, http/json, http/protobuf)" }

private def missingOtlpEndpointWarning (var : String) : Warning :=
  { code := .missingOtlpEndpoint
    «variable» := var
    value := ""
    message := s!"{var}: otlp requested but no endpoint is configured; otlp disabled" }

private def invalidDurationWarning (var value : String) (fallback : Nat) : Warning :=
  { code := .invalidDuration
    «variable» := var
    value := value
    message := s!"{var}: invalid millisecond duration '{value}'; using {fallback}" }

private def invalidNumberWarning (var value : String) (fallback : Nat) : Warning :=
  { code := .invalidNumber
    «variable» := var
    value := value
    message := s!"{var}: invalid positive integer '{value}'; using {fallback}" }

private def invalidHeaderWarning (var value : String) : Warning :=
  { code := .invalidHeader
    «variable» := var
    value := value
    message := s!"{var}: malformed header entry '{value}'; ignored" }

private def invalidResourceAttributeWarning (var value : String) : Warning :=
  { code := .invalidResourceAttribute
    «variable» := var
    value := value
    message := s!"{var}: malformed resource attribute '{value}'; ignored" }

private def unsupportedSamplerWarning (var value : String) : Warning :=
  { code := .unsupportedSampler
    «variable» := var
    value := value
    message := s!"{var}: unsupported sampler '{value}'; using always_on" }

private def invalidSamplerArgWarning (var value : String) : Warning :=
  { code := .invalidSamplerArg
    «variable» := var
    value := value
    message := s!"{var}: invalid traceidratio argument '{value}'; using always_on" }

private def unsupportedConsoleFormatWarning (var value : String) : Warning :=
  { code := .unsupportedConsoleFormat
    «variable» := var
    value := value
    message := s!"{var}: unsupported console format '{value}'; using pretty" }

private def parseBoolVar (var : String) (raw : Option String) : Bool × List Warning :=
  match trimmedNonempty? raw with
  | none => (false, [])
  | some t =>
      let low := t.toLower
      if low == "true" then (true, [])
      else if low == "false" then (false, [])
      else (false, [invalidBoolWarning var t])

private def parseProtocolVar (var : String) (raw : Option String) :
    Option Protocol × List Warning :=
  match trimmedNonempty? raw with
  | none => (none, [])
  | some t =>
      let low := t.toLower
      if low == "http/json" then (some .httpJson, [])
      else if low == "http/protobuf" then (some .httpProtobuf, [])
      else if low == "grpc" then (some .grpc, [])
      else (some (.unsupported low), [unsupportedProtocolWarning var t])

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

private def parseResourceAttributes (var : String) (raw : Option String) :
    List (String × String) × List Warning :=
  match raw with
  | none => ([], [])
  | some rawValue =>
      (String.splitOn rawValue ",").foldl (init := ([], [])) fun (acc, ws) entry =>
        let t := trimAscii entry
        if t.isEmpty then (acc, ws)
        else
          match splitFirstChar '=' t.toList with
          | none => (acc, ws ++ [invalidResourceAttributeWarning var t])
          | some (kRaw, vRaw) =>
              let k := trimAscii (String.ofList kRaw)
              let v := trimAscii (String.ofList vRaw)
              let dk := percentDecode k
              if k.isEmpty || dk.isEmpty then
                (acc, ws ++ [invalidResourceAttributeWarning var t])
              else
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

private def splitAtExponent : List Char → List Char × Option (List Char)
  | [] => ([], none)
  | c :: rest =>
      if c == 'e' || c == 'E' then ([], some rest)
      else
        let (l, e) := splitAtExponent rest
        (c :: l, e)

private def parseFloatBody (cs : List Char) (neg : Bool) : Option Float :=
  let (mantissaChars, expCharsOpt) := splitAtExponent cs
  let expResult : Option Int :=
    match expCharsOpt with
    | none => some 0
    | some ec =>
        match ec with
        | [] => none
        | s :: rest =>
            let (expNeg, ds) :=
              if s == '-' then (true, rest)
              else if s == '+' then (false, rest)
              else (false, ec)
            match parseDigitsNat? ds with
            | none => none
            | some n => some (if expNeg then -Int.ofNat n else Int.ofNat n)
  match expResult with
  | none => none
  | some expVal =>
      let (intPart, fracPart) : List Char × List Char :=
        match splitFirstChar '.' mantissaChars with
        | some (l, r) => (l, r)
        | none => (mantissaChars, [])
      let allDigits := intPart ++ fracPart
      if allDigits.isEmpty || !allDigits.all isDigitChar ||
          !intPart.all isDigitChar || !fracPart.all isDigitChar then
        none
      else
        let mantissa := allDigits.foldl (fun acc c => acc * 10 + digitVal c) 0
        let fracLen := fracPart.length
        let decimalExp : Int := expVal - Int.ofNat fracLen
        let value := Float.ofScientific mantissa (decimalExp < 0) decimalExp.natAbs
        some (if neg then Float.neg value else value)

private def parseDecimalFloat? (s : String) : Option Float :=
  match s.toList with
  | [] => none
  | '+' :: rest => parseFloatBody rest false
  | '-' :: rest => parseFloatBody rest true
  | cs => parseFloatBody cs false

private def parseNonnegNatVar (var : String) (raw : Option String) (fallback : Nat) :
    Nat × List Warning :=
  match trimmedNonempty? raw with
  | none => (fallback, [])
  | some t =>
      match parseDecimalNat? t with
      | some n => (n, [])
      | none => (fallback, [invalidDurationWarning var t fallback])

private def parsePosNatVar (var : String) (raw : Option String) (fallback : Nat) :
    Nat × List Warning :=
  match trimmedNonempty? raw with
  | none => (fallback, [])
  | some t =>
      match parseDecimalNat? t with
      | some n =>
          if n > 0 then (n, [])
          else (fallback, [invalidNumberWarning var t fallback])
      | none => (fallback, [invalidNumberWarning var t fallback])

private def dropLeadingSlashRev : List Char → List Char
  | c :: rest => if c == '/' then dropLeadingSlashRev rest else c :: rest
  | [] => []

private def stripTrailingSlashes (s : String) : String :=
  String.ofList (dropLeadingSlashRev s.toList.reverse).reverse

private def resolveEndpoint (specificRaw : Option String) (generic : Option String)
    (protocol : Protocol) (path : String) : Option String :=
  match trimmedNonempty? specificRaw with
  | some endpoint => some endpoint
  | none =>
      match protocol with
      | .grpc =>
          match generic with
          | some base => some (stripTrailingSlashes base)
          | none => some "http://localhost:4317"
      | _ =>
          match generic with
          | some base => some (stripTrailingSlashes base ++ path)
          | none => none

private def parseTlsFields (get : String → Option String) (signalPrefix : String) :
    Option String × Option String × Option String × Option String :=
  let inherit (key : String) : Option String :=
    let generic := trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{key}")
    match trimmedNonempty? (get s!"OTEL_EXPORTER_OTLP_{signalPrefix}{key}") with
    | some path => some path
    | none => generic
  (inherit "CERTIFICATE", inherit "CLIENT_CERTIFICATE", inherit "CLIENT_KEY",
    inherit "TLS_SERVER_NAME")

private def parseExporterToken? : String → Option ExporterKind
  | "none" => some .none
  | "otlp" => some .otlp
  | "console" => some .console
  | "flat" => some .flat
  | "file" => some .file
  | _ => none

private def parseExportersVar (var : String) (raw : Option String)
    (endpoint : Option String) : List ExporterKind × List Warning :=
  match raw with
  | none => (if endpoint.isSome then [.otlp] else [], [])
  | some rawValue =>
      let trimmedRaw := trimAscii rawValue
      if trimmedRaw.isEmpty then
        (if endpoint.isSome then [.otlp] else [], [])
      else
        let (list, sawNone, sawOther, ws) :=
          (String.splitOn rawValue ",").foldl (init := ([], false, false, []))
            fun (acc, sawNone, sawOther, ws) entry =>
              let t := trimAscii entry
              if t.isEmpty then (acc, sawNone, sawOther, ws)
              else
                let low := t.toLower
                match parseExporterToken? low with
                | none => (acc, sawNone, sawOther, ws ++ [unsupportedExporterWarning var t])
                | some .none => (acc, true, sawOther, ws)
                | some e =>
                    if acc.any (fun x => x == e) then
                      (acc, sawNone, true, ws)
                    else
                      (acc ++ [e], sawNone, true, ws)
        if sawNone then
          let ws' := if sawOther then ws ++ [conflictingExporterNoneWarning var] else ws
          ([], ws')
        else
          (list, ws)

private def filterExporters (exporterVariable : String) (requested : List ExporterKind)
    (endpoint : Option String) (protocol : Protocol) : List ExporterKind × List Warning :=
  let afterProtocol :=
    match protocol with
    | .httpJson => requested
    | .httpProtobuf => requested
    | .grpc => requested
    | .unsupported _ => requested.filter (fun e => e != .otlp)
  if afterProtocol.any (fun e => e == .otlp) && endpoint.isNone then
    (afterProtocol.filter (fun e => e != .otlp), [missingOtlpEndpointWarning exporterVariable])
  else
    (afterProtocol, [])

private def parseSampler (samplerRaw argRaw : Option String) : Sampler × List Warning :=
  match trimmedNonempty? samplerRaw with
  | none => (.alwaysOn, [])
  | some t =>
      match t.toLower with
      | "always_on" => (.alwaysOn, [])
      | "always_off" => (.alwaysOff, [])
      | "traceidratio" =>
          match trimmedNonempty? argRaw with
          | none => (.traceIdRatio 1.0, [])
          | some a =>
              match parseDecimalFloat? a with
              | some f =>
                  if Float.isFinite f && 0.0 <= f && f <= 1.0 then
                    (.traceIdRatio f, [])
                  else
                    (.alwaysOn, [invalidSamplerArgWarning "OTEL_TRACES_SAMPLER_ARG" a])
              | none => (.alwaysOn, [invalidSamplerArgWarning "OTEL_TRACES_SAMPLER_ARG" a])
      | _ => (.alwaysOn, [unsupportedSamplerWarning "OTEL_TRACES_SAMPLER" t])

private def parseConsoleFormat (raw : Option String) : ConsoleFormat × List Warning :=
  match trimmedNonempty? raw with
  | none => (.pretty, [])
  | some t =>
      match t.toLower with
      | "pretty" => (.pretty, [])
      | "otlp" => (.otlp, [])
      | "flat" => (.flat, [])
      | _ => (.pretty, [unsupportedConsoleFormatWarning "OTEL_CONSOLE_FORMAT" t])

namespace Config

/-- Parse a deterministic environment list; duplicate keys resolve to the last occurrence. -/
def parse (env : List (String × String)) : ParseResult :=
  let get := envLookup env
  -- 1. SDK disable
  let (sdkDisabled, wSdk) := parseBoolVar "OTEL_SDK_DISABLED" (get "OTEL_SDK_DISABLED")
  -- 2. Protocols
  let (protoGenericOpt, wProtoGeneric) :=
    parseProtocolVar "OTEL_EXPORTER_OTLP_PROTOCOL" (get "OTEL_EXPORTER_OTLP_PROTOCOL")
  let protoGeneric := protoGenericOpt.getD .httpJson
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
  -- 3. Headers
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
  let headersTraces := mergePairs headersGeneric headersTracesSpec
  let headersLogs := mergePairs headersGeneric headersLogsSpec
  let headersMetrics := mergePairs headersGeneric headersMetricsSpec
  -- 4. Timeouts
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
  -- 4b. Certificate authority, client credentials, and TLS server name
  let (certificateTraces, clientCertificateTraces, clientKeyTraces, serverNameTraces) :=
    parseTlsFields get "TRACES_"
  let (certificateLogs, clientCertificateLogs, clientKeyLogs, serverNameLogs) :=
    parseTlsFields get "LOGS_"
  let (certificateMetrics, clientCertificateMetrics, clientKeyMetrics, serverNameMetrics) :=
    parseTlsFields get "METRICS_"
  -- 5. Endpoints
  let genericEndpoint := trimmedNonempty? (get "OTEL_EXPORTER_OTLP_ENDPOINT")
  let endpointTraces :=
    resolveEndpoint (get "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT") genericEndpoint protoTraces
      "/v1/traces"
  let endpointLogs :=
    resolveEndpoint (get "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT") genericEndpoint protoLogs
      "/v1/logs"
  let endpointMetrics :=
    resolveEndpoint (get "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT") genericEndpoint protoMetrics
      "/v1/metrics"
  -- 6. Exporters
  let (expTraces0, wExpTraces0) :=
    parseExportersVar "OTEL_TRACES_EXPORTER" (get "OTEL_TRACES_EXPORTER") endpointTraces
  let (expTraces, wExpTraces1) :=
    filterExporters "OTEL_TRACES_EXPORTER" expTraces0 endpointTraces protoTraces
  let (expLogs0, wExpLogs0) :=
    parseExportersVar "OTEL_LOGS_EXPORTER" (get "OTEL_LOGS_EXPORTER") endpointLogs
  let (expLogs, wExpLogs1) :=
    filterExporters "OTEL_LOGS_EXPORTER" expLogs0 endpointLogs protoLogs
  let (expMetrics0, wExpMetrics0) :=
    parseExportersVar "OTEL_METRICS_EXPORTER" (get "OTEL_METRICS_EXPORTER") endpointMetrics
  let (expMetrics, wExpMetrics1) :=
    filterExporters "OTEL_METRICS_EXPORTER" expMetrics0 endpointMetrics protoMetrics
  -- 7. Batch
  let (maxQueueSize, wMaxQueueSize) :=
    parsePosNatVar "OTEL_BSP_MAX_QUEUE_SIZE" (get "OTEL_BSP_MAX_QUEUE_SIZE") 2048
  let (maxExportBatchSize, wMaxExportBatchSize) :=
    parsePosNatVar "OTEL_BSP_MAX_EXPORT_BATCH_SIZE"
      (get "OTEL_BSP_MAX_EXPORT_BATCH_SIZE") 512
  let (scheduleDelayMs, wScheduleDelayMs) :=
    parseNonnegNatVar "OTEL_BSP_SCHEDULE_DELAY" (get "OTEL_BSP_SCHEDULE_DELAY") 5000
  let (exportTimeoutMs, wExportTimeoutMs) :=
    parseNonnegNatVar "OTEL_BSP_EXPORT_TIMEOUT" (get "OTEL_BSP_EXPORT_TIMEOUT") 30000
  -- 8. Metric export settings
  let (metricExportIntervalMs, wMetricExportInterval) :=
    parseNonnegNatVar "OTEL_METRIC_EXPORT_INTERVAL" (get "OTEL_METRIC_EXPORT_INTERVAL") 60000
  let (metricExportTimeoutMs, wMetricExportTimeout) :=
    parseNonnegNatVar "OTEL_METRIC_EXPORT_TIMEOUT" (get "OTEL_METRIC_EXPORT_TIMEOUT") 30000
  -- 9. Sampler
  let (sampler, wSampler) :=
    parseSampler (get "OTEL_TRACES_SAMPLER") (get "OTEL_TRACES_SAMPLER_ARG")
  -- 10. Console
  let (consoleFormat, wConsole) :=
    parseConsoleFormat (get "OTEL_CONSOLE_FORMAT")
  -- 11. File
  let filePath :=
    match get "OTEL_FILE_PATH" with
    | none => ""
    | some raw => trimAscii raw
  let (fileMaxSizeBytes, wFileMaxSizeBytes) :=
    parsePosNatVar "OTEL_FILE_MAX_SIZE_BYTES" (get "OTEL_FILE_MAX_SIZE_BYTES") 10_000_000
  let (fileMaxSegments, wFileMaxSegments) :=
    parsePosNatVar "OTEL_FILE_MAX_SEGMENTS" (get "OTEL_FILE_MAX_SEGMENTS") 5
  -- 12. Resource attributes and service name
  let (resourcePairs, wResource) :=
    parseResourceAttributes "OTEL_RESOURCE_ATTRIBUTES" (get "OTEL_RESOURCE_ATTRIBUTES")
  let resourceAttributes : Attributes :=
    resourcePairs.map (fun (k, v) => (k, Value.string v))
  let serviceName : Option String :=
    match trimmedNonempty? (get "OTEL_SERVICE_NAME") with
    | some name => some name
    | none =>
        match Attributes.find? resourceAttributes Conventions.serviceName with
        | some (Value.string value) => if value.isEmpty then none else some value
        | _ => none
  let traces : SignalConfig :=
    { exporters := expTraces
      endpoint := endpointTraces
      protocol := protoTraces
      headers := headersTraces
      timeoutMs := timeoutTraces
      certificate := certificateTraces
      clientCertificate := clientCertificateTraces
      clientKey := clientKeyTraces
      serverName := serverNameTraces
      enabled := !sdkDisabled && !expTraces.isEmpty }
  let logs : SignalConfig :=
    { exporters := expLogs
      endpoint := endpointLogs
      protocol := protoLogs
      headers := headersLogs
      timeoutMs := timeoutLogs
      certificate := certificateLogs
      clientCertificate := clientCertificateLogs
      clientKey := clientKeyLogs
      serverName := serverNameLogs
      enabled := !sdkDisabled && !expLogs.isEmpty }
  let metrics : SignalConfig :=
    { exporters := expMetrics
      endpoint := endpointMetrics
      protocol := protoMetrics
      headers := headersMetrics
      timeoutMs := timeoutMetrics
      certificate := certificateMetrics
      clientCertificate := clientCertificateMetrics
      clientKey := clientKeyMetrics
      serverName := serverNameMetrics
      enabled := !sdkDisabled && !expMetrics.isEmpty }
  let batch : BatchConfig :=
    { maxQueueSize := maxQueueSize
      maxExportBatchSize := maxExportBatchSize
      scheduleDelayMs := scheduleDelayMs
      exportTimeoutMs := exportTimeoutMs }
  let config : Config :=
    { sdkDisabled := sdkDisabled
      traces := traces
      logs := logs
      metrics := metrics
      batch := batch
      metricExportIntervalMs := metricExportIntervalMs
      metricExportTimeoutMs := metricExportTimeoutMs
      sampler := sampler
      console := { format := consoleFormat }
      file :=
        { path := filePath
          maxSizeBytes := fileMaxSizeBytes
          maxSegments := fileMaxSegments }
      serviceName := serviceName
      resourceAttributes := resourceAttributes }
  let warnings :=
    wSdk
    ++ wProtoGeneric ++ wProtoTraces ++ wProtoLogs ++ wProtoMetrics
    ++ wHeadersGeneric ++ wHeadersTraces ++ wHeadersLogs ++ wHeadersMetrics
    ++ wTimeoutGeneric ++ wTimeoutTraces ++ wTimeoutLogs ++ wTimeoutMetrics
    ++ wExpTraces0 ++ wExpTraces1
    ++ wExpLogs0 ++ wExpLogs1
    ++ wExpMetrics0 ++ wExpMetrics1
    ++ wMaxQueueSize ++ wMaxExportBatchSize ++ wScheduleDelayMs ++ wExportTimeoutMs
    ++ wMetricExportInterval ++ wMetricExportTimeout
    ++ wSampler
    ++ wConsole
    ++ wFileMaxSizeBytes ++ wFileMaxSegments
    ++ wResource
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
    , "OTEL_EXPORTER_OTLP_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_TRACES_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_LOGS_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_METRICS_CLIENT_CERTIFICATE"
    , "OTEL_EXPORTER_OTLP_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_TRACES_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_LOGS_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_METRICS_CLIENT_KEY"
    , "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_LOGS_TLS_SERVER_NAME"
    , "OTEL_EXPORTER_OTLP_METRICS_TLS_SERVER_NAME"
    , "OTEL_TRACES_EXPORTER"
    , "OTEL_LOGS_EXPORTER"
    , "OTEL_METRICS_EXPORTER"
    , "OTEL_BSP_MAX_QUEUE_SIZE"
    , "OTEL_BSP_MAX_EXPORT_BATCH_SIZE"
    , "OTEL_BSP_SCHEDULE_DELAY"
    , "OTEL_BSP_EXPORT_TIMEOUT"
    , "OTEL_METRIC_EXPORT_INTERVAL"
    , "OTEL_METRIC_EXPORT_TIMEOUT"
    , "OTEL_TRACES_SAMPLER"
    , "OTEL_TRACES_SAMPLER_ARG"
    , "OTEL_CONSOLE_FORMAT"
    , "OTEL_FILE_PATH"
    , "OTEL_FILE_MAX_SIZE_BYTES"
    , "OTEL_FILE_MAX_SEGMENTS"
    , "OTEL_RESOURCE_ATTRIBUTES"
    , "OTEL_SERVICE_NAME" ]
  let mut env : List (String × String) := []
  for name in names do
    match (← IO.getEnv name) with
    | some value => env := env ++ [(name, value)]
    | none => pure ()
  pure (parse env)

end Config

end Otel
