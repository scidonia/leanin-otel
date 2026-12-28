import OtelTest.Foundation
import Otel.Config

namespace OtelTest

open Otel

/-! Behavior contract for the public `Otel.Config.parse` surface. -/

private def parseEnv (env : List (String × String)) : ParseResult :=
  Otel.Config.parse env

private def mkWarning (code : WarningCode) (varName value message : String) : Warning :=
  { code := code, «variable» := varName, value := value, message := message }

private def acceptedNonJson (p : Otel.Protocol) : Bool :=
  p != .httpJson &&
    (match p with
     | .unsupported _ => false
     | _ => true)

private def defaultSignal : SignalConfig :=
  { exporters := [], endpoint := none, protocol := .httpJson, headers := [],
    timeoutMs := 10000, enabled := false }

private def defaultConfig : Config :=
  { sdkDisabled := false
    traces := defaultSignal
    logs := defaultSignal
    metrics := defaultSignal
    batch :=
      { maxQueueSize := 2048, maxExportBatchSize := 512,
        scheduleDelayMs := 5000, exportTimeoutMs := 30000 }
    metricExportIntervalMs := 60000
    metricExportTimeoutMs := 30000
    sampler := .alwaysOn
    console := { format := .pretty }
    file := { path := "", maxSizeBytes := 10_000_000, maxSegments := 5 }
    serviceName := none
    resourceAttributes := [] }

private def allRecognizedVariables : List String :=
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

private def checkTimeouts (h : Harness) (label : String) (c : Config)
    (traces logs metrics : Nat) : IO Unit := do
  checkEq h s!"{label} traces timeoutMs" c.traces.timeoutMs traces
  checkEq h s!"{label} logs timeoutMs" c.logs.timeoutMs logs
  checkEq h s!"{label} metrics timeoutMs" c.metrics.timeoutMs metrics

/-! CFG1 — Empty, unset, whitespace, and empty-string defaults. -/

private def checkCfg1 (h : Harness) : IO Unit := do
  let empty := parseEnv []
  checkEq h "CFG1 empty env yields full defaults" empty.config defaultConfig
  checkEq h "CFG1 empty env emits no warnings" empty.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "   \t ")] : List (String × String)) do
    let r := parseEnv [("OTEL_EXPORTER_OTLP_ENDPOINT", raw)]
    checkEq h s!"CFG1 generic endpoint {label} treated as unset" r.config defaultConfig
    checkEq h s!"CFG1 generic endpoint {label} emits no warnings"
      r.warnings ([] : List Warning)
  for varName in
      ([ "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"
       , "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT"
       , "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv [(varName, raw)]
      checkEq h s!"CFG1 {varName} {label} treated as unset" r.config defaultConfig
      checkEq h s!"CFG1 {varName} {label} emits no warnings" r.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "  \t ")] : List (String × String)) do
    let rNone := parseEnv [("OTEL_TRACES_EXPORTER", raw)]
    checkEq h s!"CFG1 traces exporter {label} no endpoint defaults"
      rNone.config defaultConfig
    checkEq h s!"CFG1 traces exporter {label} no endpoint no warnings"
      rNone.warnings ([] : List Warning)
    let rGen := parseEnv
      [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318"),
       ("OTEL_TRACES_EXPORTER", raw)]
    checkEq h s!"CFG1 traces exporter {label} with generic endpoint falls back to otlp"
      rGen.config.traces.exporters ([.otlp] : List ExporterKind)
    check h s!"CFG1 traces exporter {label} with generic endpoint enables traces"
      rGen.config.traces.enabled
    checkEq h s!"CFG1 traces exporter {label} with generic endpoint no warnings"
      rGen.warnings ([] : List Warning)
  for varName in allRecognizedVariables do
    let r := parseEnv [(varName, "   \t ")]
    checkEq h s!"CFG1 whitespace {varName} yields defaults" r.config defaultConfig
    checkEq h s!"CFG1 whitespace {varName} emits no warnings"
      r.warnings ([] : List Warning)

/-! CFG2 — Generic endpoint resolution, path rules, and default enablement. -/

private def checkCfg2 (h : Harness) : IO Unit := do
  let endpointCases : List (String × String × String) :=
    [ ("plain", "http://localhost:4318", "http://localhost:4318")
    , ("single trailing slash", "http://localhost:4318/", "http://localhost:4318")
    , ("multiple trailing slashes", "http://localhost:4318///", "http://localhost:4318")
    , ("base path trailing slash", "http://localhost:4318/base/",
        "http://localhost:4318/base")
    , ("base path no slash", "http://localhost:4318/base", "http://localhost:4318/base")
    , ("surrounding whitespace", "  http://localhost:4318/  ", "http://localhost:4318")
    ]
  for (label, raw, base) in endpointCases do
    let r := parseEnv [("OTEL_EXPORTER_OTLP_ENDPOINT", raw)]
    checkEq h s!"CFG2 {label} traces endpoint"
      r.config.traces.endpoint (some s!"{base}/v1/traces")
    checkEq h s!"CFG2 {label} logs endpoint"
      r.config.logs.endpoint (some s!"{base}/v1/logs")
    checkEq h s!"CFG2 {label} metrics endpoint"
      r.config.metrics.endpoint (some s!"{base}/v1/metrics")
    for (sigLabel, sig) in
        [("traces", r.config.traces), ("logs", r.config.logs),
         ("metrics", r.config.metrics)] do
      checkEq h s!"CFG2 {label} {sigLabel} exporters"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"CFG2 {label} {sigLabel} enabled" sig.enabled
    checkEq h s!"CFG2 {label} emits no warnings" r.warnings ([] : List Warning)
  for sigVar in
      ([ "OTEL_TRACES_EXPORTER", "OTEL_LOGS_EXPORTER",
         "OTEL_METRICS_EXPORTER" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv
        [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318"), (sigVar, raw)]
      let sig :=
        if sigVar == "OTEL_TRACES_EXPORTER" then r.config.traces
        else if sigVar == "OTEL_LOGS_EXPORTER" then r.config.logs
        else r.config.metrics
      checkEq h s!"CFG2 {sigVar} {label} endpoint-gated default exporter"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"CFG2 {sigVar} {label} enabled" sig.enabled
      checkEq h s!"CFG2 {sigVar} {label} no warnings"
        r.warnings ([] : List Warning)

/-! CFG3 — Signal-specific endpoint overriding/enablement, used as written. -/

private def checkCfg3 (h : Harness) : IO Unit := do
  let r1 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://generic:4318/"),
     ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "http://Collector:4318/Custom/")]
  checkEq h "CFG3 specific traces endpoint used as written"
    r1.config.traces.endpoint (some "http://Collector:4318/Custom/")
  checkEq h "CFG3 generic logs endpoint"
    r1.config.logs.endpoint (some "http://generic:4318/v1/logs")
  checkEq h "CFG3 generic metrics endpoint"
    r1.config.metrics.endpoint (some "http://generic:4318/v1/metrics")
  for (sigLabel, sig) in
      [("traces", r1.config.traces), ("logs", r1.config.logs),
       ("metrics", r1.config.metrics)] do
    checkEq h s!"CFG3 {sigLabel} exporters" sig.exporters ([.otlp] : List ExporterKind)
    check h s!"CFG3 {sigLabel} enabled" sig.enabled
  checkEq h "CFG3 case1 no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv [("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "http://logs:4318/ingest")]
  checkEq h "CFG3 logs-only traces endpoint none"
    r2.config.traces.endpoint (none : Option String)
  checkEq h "CFG3 logs-only traces exporters empty"
    r2.config.traces.exporters ([] : List ExporterKind)
  check h "CFG3 logs-only traces disabled" (!r2.config.traces.enabled)
  checkEq h "CFG3 logs-only logs endpoint"
    r2.config.logs.endpoint (some "http://logs:4318/ingest")
  checkEq h "CFG3 logs-only logs exporters"
    r2.config.logs.exporters ([.otlp] : List ExporterKind)
  check h "CFG3 logs-only logs enabled" r2.config.logs.enabled
  checkEq h "CFG3 logs-only metrics endpoint none"
    r2.config.metrics.endpoint (none : Option String)
  checkEq h "CFG3 logs-only metrics exporters empty"
    r2.config.metrics.exporters ([] : List ExporterKind)
  check h "CFG3 logs-only metrics disabled" (!r2.config.metrics.enabled)
  checkEq h "CFG3 logs-only no warnings" r2.warnings ([] : List Warning)

  for (varName, path) in
      ([ ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "/v1/traces")
       , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "/v1/logs")
       , ("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "/v1/metrics") ] : List (String × String)) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv
        [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://generic:4318/"), (varName, raw)]
      let sig :=
        if varName == "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" then r.config.traces
        else if varName == "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" then r.config.logs
        else r.config.metrics
      checkEq h s!"CFG3 {varName} {label} falls back to generic endpoint"
        sig.endpoint (some s!"http://generic:4318{path}")
      checkEq h s!"CFG3 {varName} {label} no warnings"
        r.warnings ([] : List Warning)

  let r4 := parseEnv
    [("OTEL_METRICS_EXPORTER", "console"),
     ("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "http://m:4318/ep")]
  checkEq h "CFG3 non-default exporter keeps metrics endpoint"
    r4.config.metrics.endpoint (some "http://m:4318/ep")
  checkEq h "CFG3 non-default exporter metrics exporters"
    r4.config.metrics.exporters ([.console] : List ExporterKind)
  check h "CFG3 non-default exporter metrics enabled" r4.config.metrics.enabled
  checkEq h "CFG3 non-default exporter no warnings" r4.warnings ([] : List Warning)

  let r5 := parseEnv
    [("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "  http://collector:4318/x  ")]
  checkEq h "CFG3 specific endpoint whitespace trimmed"
    r5.config.traces.endpoint (some "http://collector:4318/x")
  checkEq h "CFG3 whitespace specific leaves logs endpoint none"
    r5.config.logs.endpoint (none : Option String)
  checkEq h "CFG3 whitespace specific no warnings"
    r5.warnings ([] : List Warning)

/-! CFG4 — ExporterKind lists: ordering, dedup, unknown, none, conflict, missing endpoint. -/

private def checkCfg4 (h : Harness) : IO Unit := do
  let r1 := parseEnv [("OTEL_TRACES_EXPORTER", "console,flat,file")]
  checkEq h "CFG4 explicit exporter order"
    r1.config.traces.exporters ([.console, .flat, .file] : List ExporterKind)
  check h "CFG4 explicit exporters enabled" r1.config.traces.enabled
  checkEq h "CFG4 explicit exporters no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_LOGS_EXPORTER", " OTLP , console , otlp ")]
  checkEq h "CFG4 trimmed lowercased dedup exporters"
    r2.config.logs.exporters ([.otlp, .console] : List ExporterKind)
  check h "CFG4 dedup exporters enabled" r2.config.logs.enabled
  checkEq h "CFG4 dedup exporters no warnings" r2.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_METRICS_EXPORTER", "otlp,bogus")]
  checkEq h "CFG4 known token kept beside unknown"
    r3.config.metrics.exporters ([.otlp] : List ExporterKind)
  check h "CFG4 known token enabled" r3.config.metrics.enabled
  checkEq h "CFG4 unknown exporter warning exact"
    r3.warnings
    [mkWarning .unsupportedExporter "OTEL_METRICS_EXPORTER" "bogus"
      "OTEL_METRICS_EXPORTER: unsupported exporter 'bogus'; ignored"]

  let r4 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_TRACES_EXPORTER", "bogus")]
  checkEq h "CFG4 all-unknown exporter yields empty list"
    r4.config.traces.exporters ([] : List ExporterKind)
  check h "CFG4 all-unknown exporter disabled" (!r4.config.traces.enabled)
  checkEq h "CFG4 all-unknown exporter no endpoint fallback and no missing warning"
    r4.warnings
    [mkWarning .unsupportedExporter "OTEL_TRACES_EXPORTER" "bogus"
      "OTEL_TRACES_EXPORTER: unsupported exporter 'bogus'; ignored"]

  let r5 := parseEnv [("OTEL_TRACES_EXPORTER", "none")]
  checkEq h "CFG4 none alone yields no exporters"
    r5.config.traces.exporters ([] : List ExporterKind)
  check h "CFG4 none alone disabled" (!r5.config.traces.enabled)
  checkEq h "CFG4 none alone no warnings" r5.warnings ([] : List Warning)

  let r6a := parseEnv [("OTEL_TRACES_EXPORTER", "none,console")]
  checkEq h "CFG4 none conflict traces no exporters"
    r6a.config.traces.exporters ([] : List ExporterKind)
  check h "CFG4 none conflict traces disabled" (!r6a.config.traces.enabled)
  checkEq h "CFG4 none conflict traces warning exact"
    r6a.warnings
    [mkWarning .conflictingExporterNone "OTEL_TRACES_EXPORTER" ""
      "OTEL_TRACES_EXPORTER: 'none' cannot be combined with other exporters; no exporters enabled"]
  let r6b := parseEnv [("OTEL_LOGS_EXPORTER", "console,none")]
  checkEq h "CFG4 none conflict logs no exporters"
    r6b.config.logs.exporters ([] : List ExporterKind)
  check h "CFG4 none conflict logs disabled" (!r6b.config.logs.enabled)
  checkEq h "CFG4 none conflict logs warning exact"
    r6b.warnings
    [mkWarning .conflictingExporterNone "OTEL_LOGS_EXPORTER" ""
      "OTEL_LOGS_EXPORTER: 'none' cannot be combined with other exporters; no exporters enabled"]

  let r7 := parseEnv [("OTEL_TRACES_EXPORTER", "otlp")]
  checkEq h "CFG4 otlp without endpoint removed"
    r7.config.traces.exporters ([] : List ExporterKind)
  check h "CFG4 otlp without endpoint disabled" (!r7.config.traces.enabled)
  checkEq h "CFG4 otlp without endpoint warning exact"
    r7.warnings
    [mkWarning .missingOtlpEndpoint "OTEL_TRACES_EXPORTER" ""
      "OTEL_TRACES_EXPORTER: otlp requested but no endpoint is configured; otlp disabled"]

  let r8 := parseEnv [("OTEL_TRACES_EXPORTER", "otlp,console")]
  checkEq h "CFG4 otlp removed while console remains"
    r8.config.traces.exporters ([.console] : List ExporterKind)
  check h "CFG4 console remains enabled" r8.config.traces.enabled
  checkEq h "CFG4 mixed missing endpoint warning exact"
    r8.warnings
    [mkWarning .missingOtlpEndpoint "OTEL_TRACES_EXPORTER" ""
      "OTEL_TRACES_EXPORTER: otlp requested but no endpoint is configured; otlp disabled"]

  let r9 := parseEnv [("OTEL_METRICS_EXPORTER", ",console,,flat,")]
  checkEq h "CFG4 empty exporter tokens ignored"
    r9.config.metrics.exporters ([.console, .flat] : List ExporterKind)
  check h "CFG4 trimmed commas enabled" r9.config.metrics.enabled
  checkEq h "CFG4 trimmed commas no warnings" r9.warnings ([] : List Warning)

  let r10 := parseEnv [("OTEL_LOGS_EXPORTER", "console,unknown,console")]
  checkEq h "CFG4 repeated known token deduplicated"
    r10.config.logs.exporters ([.console] : List ExporterKind)
  check h "CFG4 repeated known token enabled" r10.config.logs.enabled
  checkEq h "CFG4 unknown token between duplicates warns once"
    r10.warnings
    [mkWarning .unsupportedExporter "OTEL_LOGS_EXPORTER" "unknown"
      "OTEL_LOGS_EXPORTER: unsupported exporter 'unknown'; ignored"]

/-! CFG5 — SDK disable and boolean parsing. -/

private def checkCfg5 (h : Harness) : IO Unit := do
  let r1 := parseEnv
    [("OTEL_SDK_DISABLED", "true"),
     ("OTEL_TRACES_EXPORTER", "console"),
     ("OTEL_LOGS_EXPORTER", "file"),
     ("OTEL_METRICS_EXPORTER", "flat")]
  check h "CFG5 sdk disabled true" r1.config.sdkDisabled
  checkEq h "CFG5 traces exporters preserved"
    r1.config.traces.exporters ([.console] : List ExporterKind)
  checkEq h "CFG5 logs exporters preserved"
    r1.config.logs.exporters ([.file] : List ExporterKind)
  checkEq h "CFG5 metrics exporters preserved"
    r1.config.metrics.exporters ([.flat] : List ExporterKind)
  check h "CFG5 traces disabled" (!r1.config.traces.enabled)
  check h "CFG5 logs disabled" (!r1.config.logs.enabled)
  check h "CFG5 metrics disabled" (!r1.config.metrics.enabled)
  checkEq h "CFG5 disabled no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_SDK_DISABLED", "true"), ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318")]
  check h "CFG5 disabled with endpoint sdk flag" r2.config.sdkDisabled
  checkEq h "CFG5 disabled with endpoint traces endpoint"
    r2.config.traces.endpoint (some "http://e:4318/v1/traces")
  checkEq h "CFG5 disabled with endpoint logs endpoint"
    r2.config.logs.endpoint (some "http://e:4318/v1/logs")
  checkEq h "CFG5 disabled with endpoint metrics endpoint"
    r2.config.metrics.endpoint (some "http://e:4318/v1/metrics")
  checkEq h "CFG5 disabled with endpoint traces exporters preserved"
    r2.config.traces.exporters ([.otlp] : List ExporterKind)
  checkEq h "CFG5 disabled with endpoint logs exporters preserved"
    r2.config.logs.exporters ([.otlp] : List ExporterKind)
  checkEq h "CFG5 disabled with endpoint metrics exporters preserved"
    r2.config.metrics.exporters ([.otlp] : List ExporterKind)
  check h "CFG5 disabled with endpoint traces disabled" (!r2.config.traces.enabled)
  check h "CFG5 disabled with endpoint logs disabled" (!r2.config.logs.enabled)
  check h "CFG5 disabled with endpoint metrics disabled" (!r2.config.metrics.enabled)
  checkEq h "CFG5 disabled with endpoint no warnings" r2.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_SDK_DISABLED", "FALSE"), ("OTEL_TRACES_EXPORTER", "console")]
  check h "CFG5 case-insensitive false leaves sdk enabled" (!r3.config.sdkDisabled)
  check h "CFG5 false enables traces normally" r3.config.traces.enabled
  checkEq h "CFG5 false no warnings" r3.warnings ([] : List Warning)

  let boolCases : List (String × Bool × List Warning) :=
    [ ("yes", false,
        [mkWarning .invalidBool "OTEL_SDK_DISABLED" "yes"
          "OTEL_SDK_DISABLED: invalid boolean 'yes'; using false"])
    , ("maybe", false,
        [mkWarning .invalidBool "OTEL_SDK_DISABLED" "maybe"
          "OTEL_SDK_DISABLED: invalid boolean 'maybe'; using false"])
    , ("1", false,
        [mkWarning .invalidBool "OTEL_SDK_DISABLED" "1"
          "OTEL_SDK_DISABLED: invalid boolean '1'; using false"])
    , (" TRUE ", true, [])
    ]
  for (raw, expectedDisabled, expectedWarnings) in boolCases do
    let r := parseEnv
      [("OTEL_SDK_DISABLED", raw), ("OTEL_TRACES_EXPORTER", "console")]
    checkEq h s!"CFG5 sdk disabled '{raw}' parsed value"
      r.config.sdkDisabled expectedDisabled
    checkEq h s!"CFG5 sdk disabled '{raw}' signal enablement follows"
      r.config.traces.enabled (!expectedDisabled)
    checkEq h s!"CFG5 sdk disabled '{raw}' warnings exact"
      r.warnings expectedWarnings

  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r := parseEnv
      [("OTEL_SDK_DISABLED", raw), ("OTEL_TRACES_EXPORTER", "console")]
    check h s!"CFG5 sdk disabled {label} defaults false" (!r.config.sdkDisabled)
    check h s!"CFG5 sdk disabled {label} traces enabled" r.config.traces.enabled
    checkEq h s!"CFG5 sdk disabled {label} no warnings"
      r.warnings ([] : List Warning)

/-! CFG6 — Protocol acceptance, warning, override, and no approximation. -/

private def checkCfg6 (h : Harness) : IO Unit := do
  let r1 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json")]
  for (sigLabel, sig) in
      [("traces", r1.config.traces), ("logs", r1.config.logs),
       ("metrics", r1.config.metrics)] do
    checkEq h s!"CFG6 http/json {sigLabel} protocol" sig.protocol .httpJson
    checkEq h s!"CFG6 http/json {sigLabel} exporters"
      sig.exporters ([.otlp] : List ExporterKind)
    check h s!"CFG6 http/json {sigLabel} enabled" sig.enabled
  checkEq h "CFG6 http/json no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", " HTTP/JSON ")]
  for (sigLabel, sig) in
      [("traces", r2.config.traces), ("logs", r2.config.logs),
       ("metrics", r2.config.metrics)] do
    checkEq h s!"CFG6 trimmed HTTP/JSON {sigLabel} protocol" sig.protocol .httpJson
  checkEq h "CFG6 trimmed HTTP/JSON no warnings" r2.warnings ([] : List Warning)

  let r3a := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json"),
     ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "HTTP/JSON")]
  for (sigLabel, sig) in
      [("traces", r3a.config.traces), ("logs", r3a.config.logs),
       ("metrics", r3a.config.metrics)] do
    checkEq h s!"CFG6 signal override http/json {sigLabel} protocol"
      sig.protocol .httpJson
  checkEq h "CFG6 signal override http/json no warnings"
    r3a.warnings ([] : List Warning)

  let r3b := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc"),
     ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "http/json")]
  checkEq h "CFG6 generic grpc traces override protocol"
    r3b.config.traces.protocol .httpJson
  checkEq h "CFG6 generic grpc traces override exporters"
    r3b.config.traces.exporters ([.otlp] : List ExporterKind)
  check h "CFG6 generic grpc traces override enabled" r3b.config.traces.enabled
  checkEq h "CFG6 generic grpc logs protocol unsupported"
    r3b.config.logs.protocol (.unsupported "grpc")
  checkEq h "CFG6 generic grpc logs exporters empty"
    r3b.config.logs.exporters ([] : List ExporterKind)
  check h "CFG6 generic grpc logs disabled" (!r3b.config.logs.enabled)
  checkEq h "CFG6 generic grpc metrics protocol unsupported"
    r3b.config.metrics.protocol (.unsupported "grpc")
  checkEq h "CFG6 generic grpc metrics exporters empty"
    r3b.config.metrics.exporters ([] : List ExporterKind)
  check h "CFG6 generic grpc metrics disabled" (!r3b.config.metrics.enabled)
  checkEq h "CFG6 generic grpc warning exact and no missing endpoint"
    r3b.warnings
    [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_PROTOCOL" "grpc"
      "OTEL_EXPORTER_OTLP_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"]

  let r4 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc"),
     ("OTEL_LOGS_EXPORTER", "console")]
  checkEq h "CFG6 unsupported generic logs protocol"
    r4.config.logs.protocol (.unsupported "grpc")
  checkEq h "CFG6 unsupported generic logs console exporter preserved"
    r4.config.logs.exporters ([.console] : List ExporterKind)
  check h "CFG6 unsupported generic logs enabled" r4.config.logs.enabled
  checkEq h "CFG6 unsupported generic traces exporters empty"
    r4.config.traces.exporters ([] : List ExporterKind)
  check h "CFG6 unsupported generic traces disabled" (!r4.config.traces.enabled)
  checkEq h "CFG6 unsupported generic metrics exporters empty"
    r4.config.metrics.exporters ([] : List ExporterKind)
  checkEq h "CFG6 unsupported generic warning emitted once"
    r4.warnings
    [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_PROTOCOL" "grpc"
      "OTEL_EXPORTER_OTLP_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"]

  let r5 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "grpc")]
  checkEq h "CFG6 signal-specific unsupported metrics protocol"
    r5.config.metrics.protocol (.unsupported "grpc")
  checkEq h "CFG6 signal-specific unsupported metrics exporters empty"
    r5.config.metrics.exporters ([] : List ExporterKind)
  check h "CFG6 signal-specific unsupported metrics disabled"
    (!r5.config.metrics.enabled)
  checkEq h "CFG6 signal-specific unsupported traces protocol"
    r5.config.traces.protocol .httpJson
  checkEq h "CFG6 signal-specific unsupported traces exporters"
    r5.config.traces.exporters ([.otlp] : List ExporterKind)
  check h "CFG6 signal-specific unsupported traces enabled"
    r5.config.traces.enabled
  checkEq h "CFG6 signal-specific unsupported logs protocol"
    r5.config.logs.protocol .httpJson
  checkEq h "CFG6 signal-specific unsupported logs exporters"
    r5.config.logs.exporters ([.otlp] : List ExporterKind)
  check h "CFG6 signal-specific unsupported logs enabled"
    r5.config.logs.enabled
  checkEq h "CFG6 signal-specific unsupported warning exact"
    r5.warnings
    [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL"
      "grpc"
      "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"]

  let r6 := parseEnv
    [("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc"), ("OTEL_TRACES_EXPORTER", "otlp")]
  checkEq h "CFG6 unsupported no endpoint traces protocol"
    r6.config.traces.protocol (.unsupported "grpc")
  checkEq h "CFG6 unsupported no endpoint otlp removed by protocol step"
    r6.config.traces.exporters ([] : List ExporterKind)
  check h "CFG6 unsupported no endpoint traces disabled" (!r6.config.traces.enabled)
  checkEq h "CFG6 unsupported no endpoint only protocol warning"
    r6.warnings
    [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_PROTOCOL" "grpc"
      "OTEL_EXPORTER_OTLP_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"]

  let r7 := parseEnv
    [("OTEL_EXPORTER_OTLP_LOGS_PROTOCOL", "grpc"),
     ("OTEL_LOGS_EXPORTER", "file")]
  checkEq h "CFG6 non-otlp unsupported protocol exact"
    r7.config.logs.protocol (.unsupported "grpc")
  checkEq h "CFG6 non-otlp unsupported file exporter preserved"
    r7.config.logs.exporters ([.file] : List ExporterKind)
  check h "CFG6 non-otlp unsupported enabled" r7.config.logs.enabled
  checkEq h "CFG6 non-otlp unsupported only protocol warning"
    r7.warnings
    [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL" "grpc"
      "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"]

/-! CFG7 — Generic and signal-specific headers: parsing, percent-decoding, merge, malformed. -/

private def checkCfg7 (h : Harness) : IO Unit := do
  let r1 := parseEnv
    [("OTEL_EXPORTER_OTLP_HEADERS",
      "Authorization=Bearer abc,X-Custom=a=b,Empty=, ,")]
  checkEq h "CFG7 basic header parsing"
    r1.config.traces.headers
    ([("Authorization", "Bearer abc"), ("X-Custom", "a=b"), ("Empty", "")] :
      List (String × String))
  checkEq h "CFG7 basic headers no warnings" r1.warnings ([] : List Warning)

  let percentCases : List (String × String × List (String × String)) :=
    [ ("percent decode key and value", "X%2DKey=hello%20world%2Cdone",
        [("X-Key", "hello world,done")])
    , ("lowercase hex accepted", "p=a%2fb", [("p", "a/b")])
    , ("malformed percent preserved literally", "A=%Z1%2", [("A", "%Z1%2")])
    ]
  for (label, raw, expectedHeaders) in percentCases do
    let r := parseEnv [("OTEL_EXPORTER_OTLP_HEADERS", raw)]
    checkEq h s!"CFG7 {label} headers" r.config.traces.headers expectedHeaders
    checkEq h s!"CFG7 {label} no warnings" r.warnings ([] : List Warning)

  let r3 := parseEnv [("OTEL_EXPORTER_OTLP_HEADERS", "K=%FF")]
  checkEq h "CFG7 invalid UTF-8 header value falls back to raw token"
    r3.config.traces.headers ([("K", "%FF")] : List (String × String))
  checkEq h "CFG7 invalid UTF-8 no warnings" r3.warnings ([] : List Warning)

  let r4 := parseEnv
    [("OTEL_EXPORTER_OTLP_HEADERS", "noequals,=value,good=1, nochunk=2")]
  checkEq h "CFG7 malformed entries skipped, valid entries kept"
    r4.config.traces.headers
    ([("good", "1"), ("nochunk", "2")] : List (String × String))
  checkEq h "CFG7 malformed warnings in entry order exact"
    r4.warnings
    [ mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS" "noequals"
        "OTEL_EXPORTER_OTLP_HEADERS: malformed header entry 'noequals'; ignored"
    , mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS" "=value"
        "OTEL_EXPORTER_OTLP_HEADERS: malformed header entry '=value'; ignored" ]

  let r5 := parseEnv
    [("OTEL_EXPORTER_OTLP_HEADERS", "a=1,b=2,c=3"),
     ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "b=over,d=4")]
  checkEq h "CFG7 signal headers merge replaces in place and appends"
    r5.config.traces.headers
    ([("a", "1"), ("b", "over"), ("c", "3"), ("d", "4")] :
      List (String × String))
  checkEq h "CFG7 logs retain generic headers"
    r5.config.logs.headers
    ([("a", "1"), ("b", "2"), ("c", "3")] : List (String × String))
  checkEq h "CFG7 metrics retain generic headers"
    r5.config.metrics.headers
    ([("a", "1"), ("b", "2"), ("c", "3")] : List (String × String))
  checkEq h "CFG7 merge no warnings" r5.warnings ([] : List Warning)

  let r6 := parseEnv [("OTEL_EXPORTER_OTLP_HEADERS", "Key=1,key=2")]
  checkEq h "CFG7 header key comparison is case-sensitive"
    r6.config.traces.headers
    ([("Key", "1"), ("key", "2")] : List (String × String))
  checkEq h "CFG7 case-sensitive keys no warnings"
    r6.warnings ([] : List Warning)

  let r7 := parseEnv
    [("OTEL_EXPORTER_OTLP_HEADERS", "g=1"),
     ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "oops,x=2")]
  checkEq h "CFG7 signal-specific malformed still merges generic"
    r7.config.traces.headers
    ([("g", "1"), ("x", "2")] : List (String × String))
  checkEq h "CFG7 generic headers unchanged for logs"
    r7.config.logs.headers ([("g", "1")] : List (String × String))
  checkEq h "CFG7 signal-specific malformed warning exact"
    r7.warnings
    [mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_TRACES_HEADERS" "oops"
      "OTEL_EXPORTER_OTLP_TRACES_HEADERS: malformed header entry 'oops'; ignored"]

  for varName in
      ([ "OTEL_EXPORTER_OTLP_HEADERS"
       , "OTEL_EXPORTER_OTLP_TRACES_HEADERS"
       , "OTEL_EXPORTER_OTLP_LOGS_HEADERS"
       , "OTEL_EXPORTER_OTLP_METRICS_HEADERS" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv [(varName, raw)]
      checkEq h s!"CFG7 {varName} {label} traces headers empty"
        r.config.traces.headers ([] : List (String × String))
      checkEq h s!"CFG7 {varName} {label} logs headers empty"
        r.config.logs.headers ([] : List (String × String))
      checkEq h s!"CFG7 {varName} {label} metrics headers empty"
        r.config.metrics.headers ([] : List (String × String))
      checkEq h s!"CFG7 {varName} {label} no warnings"
        r.warnings ([] : List Warning)

/-! CFG8 — OTLP timeout defaults, generic inheritance, overrides, invalid warnings. -/

private def checkCfg8 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkTimeouts h "CFG8 unset" r1.config 10000 10000 10000
  checkEq h "CFG8 unset no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", "2500")]
  checkTimeouts h "CFG8 generic 2500" r2.config 2500 2500 2500
  checkEq h "CFG8 generic 2500 no warnings" r2.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_EXPORTER_OTLP_TIMEOUT", "2500"),
     ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "1200")]
  checkTimeouts h "CFG8 traces override" r3.config 1200 2500 2500
  checkEq h "CFG8 traces override no warnings" r3.warnings ([] : List Warning)

  let r4a := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", "0")]
  checkTimeouts h "CFG8 generic zero accepted" r4a.config 0 0 0
  checkEq h "CFG8 generic zero no warnings" r4a.warnings ([] : List Warning)
  let r4b := parseEnv
    [("OTEL_EXPORTER_OTLP_TIMEOUT", "2500"),
     ("OTEL_EXPORTER_OTLP_LOGS_TIMEOUT", "0")]
  checkTimeouts h "CFG8 signal zero overrides positive generic" r4b.config 2500 0 2500
  checkEq h "CFG8 signal zero no warnings" r4b.warnings ([] : List Warning)

  let r5 := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", "abc")]
  checkTimeouts h "CFG8 invalid generic falls back" r5.config 10000 10000 10000
  checkEq h "CFG8 invalid generic warning exact"
    r5.warnings
    [mkWarning .invalidDuration "OTEL_EXPORTER_OTLP_TIMEOUT" "abc"
      "OTEL_EXPORTER_OTLP_TIMEOUT: invalid millisecond duration 'abc'; using 10000"]

  let r6 := parseEnv
    [("OTEL_EXPORTER_OTLP_TIMEOUT", "2500"),
     ("OTEL_EXPORTER_OTLP_LOGS_TIMEOUT", "1.5")]
  checkTimeouts h "CFG8 invalid signal inherits generic fallback" r6.config 2500 2500 2500
  checkEq h "CFG8 invalid signal warning exact"
    r6.warnings
    [mkWarning .invalidDuration "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT" "1.5"
      "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT: invalid millisecond duration '1.5'; using 2500"]

  let r7a := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", "-5")]
  checkTimeouts h "CFG8 negative rejected" r7a.config 10000 10000 10000
  checkEq h "CFG8 negative warning exact"
    r7a.warnings
    [mkWarning .invalidDuration "OTEL_EXPORTER_OTLP_TIMEOUT" "-5"
      "OTEL_EXPORTER_OTLP_TIMEOUT: invalid millisecond duration '-5'; using 10000"]
  let r7b := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", " 3000 ")]
  checkTimeouts h "CFG8 trimmed valid accepted" r7b.config 3000 3000 3000
  checkEq h "CFG8 trimmed valid no warnings" r7b.warnings ([] : List Warning)

  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let rGen := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", raw)]
    checkTimeouts h s!"CFG8 generic {label} defaults" rGen.config 10000 10000 10000
    checkEq h s!"CFG8 generic {label} no warnings"
      rGen.warnings ([] : List Warning)
  for varName in
      ([ "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT"
       , "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT"
       , "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv
        [("OTEL_EXPORTER_OTLP_TIMEOUT", "2500"), (varName, raw)]
      checkTimeouts h s!"CFG8 {varName} {label} inherits generic"
        r.config 2500 2500 2500
      checkEq h s!"CFG8 {varName} {label} no warnings"
        r.warnings ([] : List Warning)

/-! CFG9 — Batch settings: queue size, batch size, schedule delay, export timeout. -/

private def checkCfg9 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG9 default batch config" r1.config.batch
    ({ maxQueueSize := 2048, maxExportBatchSize := 512,
       scheduleDelayMs := 5000, exportTimeoutMs := 30000 } : BatchConfig)
  checkEq h "CFG9 defaults no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_BSP_MAX_QUEUE_SIZE", "4096"),
     ("OTEL_BSP_MAX_EXPORT_BATCH_SIZE", "1024"),
     ("OTEL_BSP_SCHEDULE_DELAY", "1500"),
     ("OTEL_BSP_EXPORT_TIMEOUT", "5000")]
  checkEq h "CFG9 valid batch overrides" r2.config.batch
    ({ maxQueueSize := 4096, maxExportBatchSize := 1024,
       scheduleDelayMs := 1500, exportTimeoutMs := 5000 } : BatchConfig)
  checkEq h "CFG9 valid overrides no warnings" r2.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_BSP_SCHEDULE_DELAY", "0"), ("OTEL_BSP_EXPORT_TIMEOUT", "0")]
  checkEq h "CFG9 zero durations accepted" r3.config.batch
    ({ maxQueueSize := 2048, maxExportBatchSize := 512,
       scheduleDelayMs := 0, exportTimeoutMs := 0 } : BatchConfig)
  checkEq h "CFG9 zero durations no warnings" r3.warnings ([] : List Warning)

  let r4a := parseEnv [("OTEL_BSP_MAX_QUEUE_SIZE", "0")]
  checkEq h "CFG9 queue zero falls back"
    r4a.config.batch.maxQueueSize 2048
  checkEq h "CFG9 queue zero warning exact"
    r4a.warnings
    [mkWarning .invalidNumber "OTEL_BSP_MAX_QUEUE_SIZE" "0"
      "OTEL_BSP_MAX_QUEUE_SIZE: invalid positive integer '0'; using 2048"]
  let r4b := parseEnv [("OTEL_BSP_MAX_EXPORT_BATCH_SIZE", "-1")]
  checkEq h "CFG9 batch size negative falls back"
    r4b.config.batch.maxExportBatchSize 512
  checkEq h "CFG9 batch size negative warning exact"
    r4b.warnings
    [mkWarning .invalidNumber "OTEL_BSP_MAX_EXPORT_BATCH_SIZE" "-1"
      "OTEL_BSP_MAX_EXPORT_BATCH_SIZE: invalid positive integer '-1'; using 512"]

  let r5a := parseEnv [("OTEL_BSP_SCHEDULE_DELAY", "abc")]
  checkEq h "CFG9 schedule delay invalid falls back"
    r5a.config.batch.scheduleDelayMs 5000
  checkEq h "CFG9 schedule delay invalid warning exact"
    r5a.warnings
    [mkWarning .invalidDuration "OTEL_BSP_SCHEDULE_DELAY" "abc"
      "OTEL_BSP_SCHEDULE_DELAY: invalid millisecond duration 'abc'; using 5000"]
  let r5b := parseEnv [("OTEL_BSP_EXPORT_TIMEOUT", "1.5")]
  checkEq h "CFG9 export timeout invalid falls back"
    r5b.config.batch.exportTimeoutMs 30000
  checkEq h "CFG9 export timeout invalid warning exact"
    r5b.warnings
    [mkWarning .invalidDuration "OTEL_BSP_EXPORT_TIMEOUT" "1.5"
      "OTEL_BSP_EXPORT_TIMEOUT: invalid millisecond duration '1.5'; using 30000"]

  for varName in
      ([ "OTEL_BSP_MAX_QUEUE_SIZE", "OTEL_BSP_MAX_EXPORT_BATCH_SIZE",
         "OTEL_BSP_SCHEDULE_DELAY", "OTEL_BSP_EXPORT_TIMEOUT" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv [(varName, raw)]
      checkEq h s!"CFG9 {varName} {label} keeps defaults" r.config.batch
        ({ maxQueueSize := 2048, maxExportBatchSize := 512,
           scheduleDelayMs := 5000, exportTimeoutMs := 30000 } : BatchConfig)
      checkEq h s!"CFG9 {varName} {label} no warnings"
        r.warnings ([] : List Warning)

/-! CFG10 — Metric export interval and timeout. -/

private def checkCfg10 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG10 unset interval default" r1.config.metricExportIntervalMs 60000
  checkEq h "CFG10 unset timeout default" r1.config.metricExportTimeoutMs 30000
  checkEq h "CFG10 unset no warnings" r1.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_METRIC_EXPORT_INTERVAL", "120000"),
     ("OTEL_METRIC_EXPORT_TIMEOUT", "15000")]
  checkEq h "CFG10 interval override" r2.config.metricExportIntervalMs 120000
  checkEq h "CFG10 timeout override" r2.config.metricExportTimeoutMs 15000
  checkEq h "CFG10 overrides no warnings" r2.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_METRIC_EXPORT_INTERVAL", "0"), ("OTEL_METRIC_EXPORT_TIMEOUT", "0")]
  checkEq h "CFG10 zero interval accepted" r3.config.metricExportIntervalMs 0
  checkEq h "CFG10 zero timeout accepted" r3.config.metricExportTimeoutMs 0
  checkEq h "CFG10 zeros no warnings" r3.warnings ([] : List Warning)

  let r4 := parseEnv [("OTEL_METRIC_EXPORT_INTERVAL", "abc")]
  checkEq h "CFG10 invalid interval falls back"
    r4.config.metricExportIntervalMs 60000
  checkEq h "CFG10 invalid interval warning exact"
    r4.warnings
    [mkWarning .invalidDuration "OTEL_METRIC_EXPORT_INTERVAL" "abc"
      "OTEL_METRIC_EXPORT_INTERVAL: invalid millisecond duration 'abc'; using 60000"]

  let r5 := parseEnv [("OTEL_METRIC_EXPORT_TIMEOUT", "-5")]
  checkEq h "CFG10 invalid timeout falls back"
    r5.config.metricExportTimeoutMs 30000
  checkEq h "CFG10 invalid timeout warning exact"
    r5.warnings
    [mkWarning .invalidDuration "OTEL_METRIC_EXPORT_TIMEOUT" "-5"
      "OTEL_METRIC_EXPORT_TIMEOUT: invalid millisecond duration '-5'; using 30000"]

  for varName in
      ([ "OTEL_METRIC_EXPORT_INTERVAL", "OTEL_METRIC_EXPORT_TIMEOUT" ] : List String) do
    for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
      let r := parseEnv [(varName, raw)]
      checkEq h s!"CFG10 {varName} {label} keeps defaults"
        r.config.metricExportIntervalMs 60000
      checkEq h s!"CFG10 {varName} {label} keeps timeout default"
        r.config.metricExportTimeoutMs 30000
      checkEq h s!"CFG10 {varName} {label} no warnings"
        r.warnings ([] : List Warning)

/-! CFG11 — Trace sampler parsing and argument validation. -/

private def checkCfg11 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG11 unset sampler alwaysOn" r1.config.sampler .alwaysOn
  checkEq h "CFG11 unset no warnings" r1.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r := parseEnv [("OTEL_TRACES_SAMPLER", raw)]
    checkEq h s!"CFG11 sampler {label} alwaysOn" r.config.sampler .alwaysOn
    checkEq h s!"CFG11 sampler {label} no warnings"
      r.warnings ([] : List Warning)

  let samplerCases : List (String × Sampler) :=
    [ ("always_on", .alwaysOn)
    , ("always_off", .alwaysOff)
    , (" ALWAYS_OFF ", .alwaysOff)
    ]
  for (raw, expected) in samplerCases do
    let r := parseEnv [("OTEL_TRACES_SAMPLER", raw)]
    checkEq h s!"CFG11 sampler '{raw}'" r.config.sampler expected
    checkEq h s!"CFG11 sampler '{raw}' no warnings"
      r.warnings ([] : List Warning)

  let r3a := parseEnv [("OTEL_TRACES_SAMPLER", "traceidratio")]
  checkEq h "CFG11 traceidratio no arg defaults 1.0"
    r3a.config.sampler (.traceIdRatio (1.0 : Float))
  checkEq h "CFG11 traceidratio no arg no warnings"
    r3a.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r := parseEnv
      [("OTEL_TRACES_SAMPLER", "traceidratio"),
       ("OTEL_TRACES_SAMPLER_ARG", raw)]
    checkEq h s!"CFG11 traceidratio {label} arg defaults 1.0"
      r.config.sampler (.traceIdRatio (1.0 : Float))
    checkEq h s!"CFG11 traceidratio {label} arg no warnings"
      r.warnings ([] : List Warning)

  let validArgs : List (String × Float) :=
    [ ("0.25", (0.25 : Float))
    , ("0", (0.0 : Float))
    , ("1", (1.0 : Float))
    , ("0.0", (0.0 : Float))
    , ("1.0", (1.0 : Float))
    ]
  for (raw, expected) in validArgs do
    let r := parseEnv
      [("OTEL_TRACES_SAMPLER", "traceidratio"),
       ("OTEL_TRACES_SAMPLER_ARG", raw)]
    checkEq h s!"CFG11 traceidratio valid arg {raw}"
      r.config.sampler (.traceIdRatio expected)
    checkEq h s!"CFG11 traceidratio valid arg {raw} no warnings"
      r.warnings ([] : List Warning)

  let invalidArgs : List (String × String) :=
    [ ("1.5", "1.5")
    , ("-0.1", "-0.1")
    , ("abc", "abc")
    , ("nan", "nan")
    , (" 1.5 ", "1.5")
    ]
  for (raw, trimmed) in invalidArgs do
    let r := parseEnv
      [("OTEL_TRACES_SAMPLER", "traceidratio"),
       ("OTEL_TRACES_SAMPLER_ARG", raw)]
    checkEq h s!"CFG11 traceidratio invalid arg '{raw}' falls back alwaysOn"
      r.config.sampler .alwaysOn
    checkEq h s!"CFG11 traceidratio invalid arg '{raw}' warning exact"
      r.warnings
      [mkWarning .invalidSamplerArg "OTEL_TRACES_SAMPLER_ARG" trimmed
        s!"OTEL_TRACES_SAMPLER_ARG: invalid traceidratio argument '{trimmed}'; using always_on"]

  let r6a := parseEnv
    [("OTEL_TRACES_SAMPLER", "always_on"), ("OTEL_TRACES_SAMPLER_ARG", "bad")]
  checkEq h "CFG11 arg ignored for always_on" r6a.config.sampler .alwaysOn
  checkEq h "CFG11 arg ignored for always_on no warnings"
    r6a.warnings ([] : List Warning)
  let r6b := parseEnv
    [("OTEL_TRACES_SAMPLER", "bogus"), ("OTEL_TRACES_SAMPLER_ARG", "bad")]
  checkEq h "CFG11 unsupported sampler ignores arg" r6b.config.sampler .alwaysOn
  checkEq h "CFG11 unsupported sampler warns only unsupportedSampler"
    r6b.warnings
    [mkWarning .unsupportedSampler "OTEL_TRACES_SAMPLER" "bogus"
      "OTEL_TRACES_SAMPLER: unsupported sampler 'bogus'; using always_on"]

  let r7 := parseEnv [("OTEL_TRACES_SAMPLER", "bogus")]
  checkEq h "CFG11 unsupported sampler falls back alwaysOn"
    r7.config.sampler .alwaysOn
  checkEq h "CFG11 unsupported sampler warning exact"
    r7.warnings
    [mkWarning .unsupportedSampler "OTEL_TRACES_SAMPLER" "bogus"
      "OTEL_TRACES_SAMPLER: unsupported sampler 'bogus'; using always_on"]

  let r8 := parseEnv [("OTEL_TRACES_SAMPLER_ARG", "bad")]
  checkEq h "CFG11 arg without sampler defaults alwaysOn"
    r8.config.sampler .alwaysOn
  checkEq h "CFG11 arg without sampler no warnings"
    r8.warnings ([] : List Warning)

/-! CFG12 — Console format. -/

private def checkCfg12 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG12 unset console format pretty"
    r1.config.console.format .pretty
  checkEq h "CFG12 unset console no warnings" r1.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r := parseEnv [("OTEL_CONSOLE_FORMAT", raw)]
    checkEq h s!"CFG12 {label} console format pretty"
      r.config.console.format .pretty
    checkEq h s!"CFG12 {label} console no warnings"
      r.warnings ([] : List Warning)

  let formatCases : List (String × ConsoleFormat) :=
    [ ("pretty", .pretty)
    , ("otlp", .otlp)
    , ("flat", .flat)
    , (" OTLP ", .otlp)
    ]
  for (raw, expected) in formatCases do
    let r := parseEnv [("OTEL_CONSOLE_FORMAT", raw)]
    checkEq h s!"CFG12 console format '{raw}'" r.config.console.format expected
    checkEq h s!"CFG12 console format '{raw}' no warnings"
      r.warnings ([] : List Warning)

  let r3 := parseEnv [("OTEL_CONSOLE_FORMAT", "yaml")]
  checkEq h "CFG12 invalid console format falls back pretty"
    r3.config.console.format .pretty
  checkEq h "CFG12 invalid console format warning exact"
    r3.warnings
    [mkWarning .unsupportedConsoleFormat "OTEL_CONSOLE_FORMAT" "yaml"
      "OTEL_CONSOLE_FORMAT: unsupported console format 'yaml'; using pretty"]

/-! CFG13 — File settings: path, max size bytes, max segments. -/

private def checkCfg13 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG13 unset file config"
    r1.config.file
    ({ path := "", maxSizeBytes := 10_000_000, maxSegments := 5 } : FileConfig)
  checkEq h "CFG13 unset file no warnings" r1.warnings ([] : List Warning)

  let pathCases : List (String × String) :=
    [ (" /var/log/otel.log ", "/var/log/otel.log")
    , (" /Var/Log/OTel.log ", "/Var/Log/OTel.log")
    , ("   ", "")
    , ("", "")
    ]
  for (raw, expected) in pathCases do
    let r := parseEnv [("OTEL_FILE_PATH", raw)]
    checkEq h s!"CFG13 file path '{raw}' trimmed" r.config.file.path expected
    checkEq h s!"CFG13 file path '{raw}' no warnings"
      r.warnings ([] : List Warning)

  let r3 := parseEnv
    [("OTEL_FILE_MAX_SIZE_BYTES", "5000000"), ("OTEL_FILE_MAX_SEGMENTS", "3")]
  checkEq h "CFG13 file overrides"
    r3.config.file
    ({ path := "", maxSizeBytes := 5000000, maxSegments := 3 } : FileConfig)
  checkEq h "CFG13 file overrides no warnings"
    r3.warnings ([] : List Warning)

  let r4a := parseEnv [("OTEL_FILE_MAX_SIZE_BYTES", "0")]
  checkEq h "CFG13 size zero falls back"
    r4a.config.file.maxSizeBytes 10_000_000
  checkEq h "CFG13 size zero warning exact"
    r4a.warnings
    [mkWarning .invalidNumber "OTEL_FILE_MAX_SIZE_BYTES" "0"
      "OTEL_FILE_MAX_SIZE_BYTES: invalid positive integer '0'; using 10000000"]
  let r4b := parseEnv [("OTEL_FILE_MAX_SEGMENTS", "-1")]
  checkEq h "CFG13 segments negative falls back"
    r4b.config.file.maxSegments 5
  checkEq h "CFG13 segments negative warning exact"
    r4b.warnings
    [mkWarning .invalidNumber "OTEL_FILE_MAX_SEGMENTS" "-1"
      "OTEL_FILE_MAX_SEGMENTS: invalid positive integer '-1'; using 5"]

  let r5a := parseEnv [("OTEL_FILE_MAX_SIZE_BYTES", "abc")]
  checkEq h "CFG13 non-numeric size falls back"
    r5a.config.file.maxSizeBytes 10_000_000
  checkEq h "CFG13 non-numeric size warning exact"
    r5a.warnings
    [mkWarning .invalidNumber "OTEL_FILE_MAX_SIZE_BYTES" "abc"
      "OTEL_FILE_MAX_SIZE_BYTES: invalid positive integer 'abc'; using 10000000"]
  let r5b := parseEnv [("OTEL_FILE_MAX_SEGMENTS", "abc")]
  checkEq h "CFG13 non-numeric segments falls back"
    r5b.config.file.maxSegments 5
  checkEq h "CFG13 non-numeric segments warning exact"
    r5b.warnings
    [mkWarning .invalidNumber "OTEL_FILE_MAX_SEGMENTS" "abc"
      "OTEL_FILE_MAX_SEGMENTS: invalid positive integer 'abc'; using 5"]

/-! CFG14 — Resource attribute parsing and percent-decoding. -/

private def checkCfg14 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG14 unset resource attributes empty"
    r1.config.resourceAttributes ([] : Attributes)
  checkEq h "CFG14 unset no warnings" r1.warnings ([] : List Warning)
  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", raw)]
    checkEq h s!"CFG14 {label} attributes empty"
      r.config.resourceAttributes ([] : Attributes)
    checkEq h s!"CFG14 {label} no warnings" r.warnings ([] : List Warning)

  let r2 := parseEnv
    [("OTEL_RESOURCE_ATTRIBUTES",
      " k = v , service.name = checkout , a=b=c , empty= ")]
  checkEq h "CFG14 basic resource attribute parsing"
    r2.config.resourceAttributes
    ([ ("k", Value.string "v")
     , ("service.name", Value.string "checkout")
     , ("a", Value.string "b=c")
     , ("empty", Value.string "") ] : Attributes)
  checkEq h "CFG14 basic no warnings" r2.warnings ([] : List Warning)

  let percentCases : List (String × String × Attributes) :=
    [ ("percent decode key and value", "k%20x=v%2C1,%61%3Db=c",
        [("k x", Value.string "v,1"), ("a=b", Value.string "c")])
    , ("malformed percent preserved", "a=%Z1", [("a", Value.string "%Z1")])
    , ("lowercase hex accepted", "p=a%2fb", [("p", Value.string "a/b")])
    ]
  for (label, raw, expected) in percentCases do
    let r := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", raw)]
    checkEq h s!"CFG14 {label}" r.config.resourceAttributes expected
    checkEq h s!"CFG14 {label} no warnings" r.warnings ([] : List Warning)

  let r4 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "K=%FF")]
  checkEq h "CFG14 invalid UTF-8 resource value falls back raw"
    r4.config.resourceAttributes ([("K", Value.string "%FF")] : Attributes)
  checkEq h "CFG14 invalid UTF-8 no warnings" r4.warnings ([] : List Warning)

  let r5 := parseEnv
    [("OTEL_RESOURCE_ATTRIBUTES", "noequals,=value,valid=1")]
  checkEq h "CFG14 malformed entries skipped"
    r5.config.resourceAttributes ([("valid", Value.string "1")] : Attributes)
  checkEq h "CFG14 malformed warnings in entry order exact"
    r5.warnings
    [ mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "noequals"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute 'noequals'; ignored"
    , mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "=value"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute '=value'; ignored" ]

  let r6 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "a=1,b=2,a=3")]
  checkEq h "CFG14 duplicate key replaces in first-seen position"
    r6.config.resourceAttributes
    ([("a", Value.string "3"), ("b", Value.string "2")] : Attributes)
  checkEq h "CFG14 duplicate key no warnings" r6.warnings ([] : List Warning)

  let r7 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "Key=1,key=2")]
  checkEq h "CFG14 resource keys case-sensitive"
    r7.config.resourceAttributes
    ([("Key", Value.string "1"), ("key", Value.string "2")] : Attributes)
  checkEq h "CFG14 case-sensitive no warnings" r7.warnings ([] : List Warning)

  let r8 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "k=v,service.name=svc")]
  checkEq h "CFG14 service.name entry retained in resource attributes"
    r8.config.resourceAttributes
    ([("k", Value.string "v"), ("service.name", Value.string "svc")] : Attributes)
  checkEq h "CFG14 service.name entry no warnings"
    r8.warnings ([] : List Warning)

/-! CFG15 — Service-name precedence in configuration. -/

private def checkCfg15 (h : Harness) : IO Unit := do
  let r1 := parseEnv []
  checkEq h "CFG15 neither set serviceName none"
    r1.config.serviceName (none : Option String)

  let r2 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "service.name=from-attr")]
  checkEq h "CFG15 resource attribute service name"
    r2.config.serviceName (some "from-attr")
  checkEq h "CFG15 resource attribute retained"
    r2.config.resourceAttributes
    ([("service.name", Value.string "from-attr")] : Attributes)

  let nameCases : List (String × String) :=
    [ ("  svc  ", "svc")
    , ("svc%20x", "svc%20x")
    ]
  for (raw, expected) in nameCases do
    let r := parseEnv [("OTEL_SERVICE_NAME", raw)]
    checkEq h s!"CFG15 env service name '{raw}'" r.config.serviceName (some expected)

  let r4 := parseEnv
    [("OTEL_SERVICE_NAME", "from-env"),
     ("OTEL_RESOURCE_ATTRIBUTES", "service.name=from-attr")]
  checkEq h "CFG15 env service name wins over resource"
    r4.config.serviceName (some "from-env")
  checkEq h "CFG15 env win keeps resource attribute"
    r4.config.resourceAttributes
    ([("service.name", Value.string "from-attr")] : Attributes)

  for (label, raw) in ([("empty", ""), ("whitespace", "   ")] : List (String × String)) do
    let r5 := parseEnv
      [("OTEL_SERVICE_NAME", raw),
       ("OTEL_RESOURCE_ATTRIBUTES", "service.name=my%20svc")]
    checkEq h s!"CFG15 {label} env falls to decoded attribute"
      r5.config.serviceName (some "my svc")

  let r6a := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "service.name=")]
  checkEq h "CFG15 empty resource service name yields none"
    r6a.config.serviceName (none : Option String)
  let r6b := parseEnv
    [("OTEL_SERVICE_NAME", ""), ("OTEL_RESOURCE_ATTRIBUTES", "service.name=")]
  checkEq h "CFG15 empty env and empty resource yields none"
    r6b.config.serviceName (none : Option String)
  let r6c := parseEnv [("OTEL_SERVICE_NAME", "")]
  checkEq h "CFG15 empty env absent resource yields none"
    r6c.config.serviceName (none : Option String)

  let r7 := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "service.name=my%20svc")]
  checkEq h "CFG15 decoded resource attribute service name"
    r7.config.serviceName (some "my svc")

/-! CFG16 — All twelve warning codes and exact message templates. -/

private def checkCfg16 (h : Harness) : IO Unit := do
  let cases : List (String × List (String × String) × List Warning) :=
    [ ("invalidBool", [("OTEL_SDK_DISABLED", "maybe")],
        [mkWarning .invalidBool "OTEL_SDK_DISABLED" "maybe"
          "OTEL_SDK_DISABLED: invalid boolean 'maybe'; using false"])
    , ("unsupportedExporter", [("OTEL_TRACES_EXPORTER", "bogus")],
        [mkWarning .unsupportedExporter "OTEL_TRACES_EXPORTER" "bogus"
          "OTEL_TRACES_EXPORTER: unsupported exporter 'bogus'; ignored"])
    , ("conflictingExporterNone", [("OTEL_LOGS_EXPORTER", "none,console")],
        [mkWarning .conflictingExporterNone "OTEL_LOGS_EXPORTER" ""
          "OTEL_LOGS_EXPORTER: 'none' cannot be combined with other exporters; no exporters enabled"])
    , ("unsupportedProtocol", [("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")],
        [mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_PROTOCOL" "grpc"
          "OTEL_EXPORTER_OTLP_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"])
    , ("missingOtlpEndpoint", [("OTEL_TRACES_EXPORTER", "otlp")],
        [mkWarning .missingOtlpEndpoint "OTEL_TRACES_EXPORTER" ""
          "OTEL_TRACES_EXPORTER: otlp requested but no endpoint is configured; otlp disabled"])
    , ("invalidDuration", [("OTEL_EXPORTER_OTLP_TIMEOUT", "bad")],
        [mkWarning .invalidDuration "OTEL_EXPORTER_OTLP_TIMEOUT" "bad"
          "OTEL_EXPORTER_OTLP_TIMEOUT: invalid millisecond duration 'bad'; using 10000"])
    , ("invalidNumber", [("OTEL_BSP_MAX_QUEUE_SIZE", "0")],
        [mkWarning .invalidNumber "OTEL_BSP_MAX_QUEUE_SIZE" "0"
          "OTEL_BSP_MAX_QUEUE_SIZE: invalid positive integer '0'; using 2048"])
    , ("invalidHeader", [("OTEL_EXPORTER_OTLP_HEADERS", "bad")],
        [mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS" "bad"
          "OTEL_EXPORTER_OTLP_HEADERS: malformed header entry 'bad'; ignored"])
    , ("invalidResourceAttribute", [("OTEL_RESOURCE_ATTRIBUTES", "bad")],
        [mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "bad"
          "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute 'bad'; ignored"])
    , ("unsupportedSampler", [("OTEL_TRACES_SAMPLER", "bogus")],
        [mkWarning .unsupportedSampler "OTEL_TRACES_SAMPLER" "bogus"
          "OTEL_TRACES_SAMPLER: unsupported sampler 'bogus'; using always_on"])
    , ("invalidSamplerArg",
        [("OTEL_TRACES_SAMPLER", "traceidratio"),
         ("OTEL_TRACES_SAMPLER_ARG", "2")],
        [mkWarning .invalidSamplerArg "OTEL_TRACES_SAMPLER_ARG" "2"
          "OTEL_TRACES_SAMPLER_ARG: invalid traceidratio argument '2'; using always_on"])
    , ("unsupportedConsoleFormat", [("OTEL_CONSOLE_FORMAT", "yaml")],
        [mkWarning .unsupportedConsoleFormat "OTEL_CONSOLE_FORMAT" "yaml"
          "OTEL_CONSOLE_FORMAT: unsupported console format 'yaml'; using pretty"])
    ]
  for (label, env, expectedWarnings) in cases do
    let r := parseEnv env
    checkEq h s!"CFG16 {label} exact warning structure"
      r.warnings expectedWarnings

  check h "CFG16 invalidBool fallback false"
    (!(parseEnv [("OTEL_SDK_DISABLED", "maybe")]).config.sdkDisabled)
  let rExp := parseEnv [("OTEL_TRACES_EXPORTER", "bogus")]
  checkEq h "CFG16 unsupportedExporter fallback exporters empty"
    rExp.config.traces.exporters ([] : List ExporterKind)
  check h "CFG16 unsupportedExporter fallback disabled"
    (!rExp.config.traces.enabled)
  let rNone := parseEnv [("OTEL_LOGS_EXPORTER", "none,console")]
  checkEq h "CFG16 conflictingExporterNone fallback exporters empty"
    rNone.config.logs.exporters ([] : List ExporterKind)
  let rProto := parseEnv [("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")]
  checkEq h "CFG16 unsupportedProtocol fallback protocol"
    rProto.config.traces.protocol (.unsupported "grpc")
  let rMissing := parseEnv [("OTEL_TRACES_EXPORTER", "otlp")]
  checkEq h "CFG16 missingOtlpEndpoint fallback exporters empty"
    rMissing.config.traces.exporters ([] : List ExporterKind)
  let rDur := parseEnv [("OTEL_EXPORTER_OTLP_TIMEOUT", "bad")]
  checkEq h "CFG16 invalidDuration fallback timeout"
    rDur.config.traces.timeoutMs 10000
  let rNum := parseEnv [("OTEL_BSP_MAX_QUEUE_SIZE", "0")]
  checkEq h "CFG16 invalidNumber fallback queue"
    rNum.config.batch.maxQueueSize 2048
  let rHdr := parseEnv [("OTEL_EXPORTER_OTLP_HEADERS", "bad")]
  checkEq h "CFG16 invalidHeader fallback headers empty"
    rHdr.config.traces.headers ([] : List (String × String))
  let rAttr := parseEnv [("OTEL_RESOURCE_ATTRIBUTES", "bad")]
  checkEq h "CFG16 invalidResourceAttribute fallback attributes empty"
    rAttr.config.resourceAttributes ([] : Attributes)
  let rSampler := parseEnv [("OTEL_TRACES_SAMPLER", "bogus")]
  checkEq h "CFG16 unsupportedSampler fallback sampler"
    rSampler.config.sampler .alwaysOn
  let rArg := parseEnv
    [("OTEL_TRACES_SAMPLER", "traceidratio"),
     ("OTEL_TRACES_SAMPLER_ARG", "2")]
  checkEq h "CFG16 invalidSamplerArg fallback sampler"
    rArg.config.sampler .alwaysOn
  let rFmt := parseEnv [("OTEL_CONSOLE_FORMAT", "yaml")]
  checkEq h "CFG16 unsupportedConsoleFormat fallback format"
    rFmt.config.console.format .pretty

/-! CFG17 — Deterministic warning ordering, input list semantics, and API surface. -/

private def checkCfg17 (h : Harness) : IO Unit := do
  let compound : List (String × String) :=
    [ ("OTEL_RESOURCE_ATTRIBUTES", "bad")
    , ("OTEL_BSP_MAX_QUEUE_SIZE", "0")
    , ("OTEL_SDK_DISABLED", "maybe")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_HEADERS", "bad1,=bad2")
    , ("OTEL_EXPORTER_OTLP_TIMEOUT", "abc")
    , ("OTEL_TRACES_EXPORTER", "bogus")
    , ("OTEL_LOGS_EXPORTER", "none,console")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "abc")
    , ("OTEL_TRACES_SAMPLER_ARG", "2")
    , ("OTEL_TRACES_SAMPLER", "traceidratio")
    , ("OTEL_CONSOLE_FORMAT", "yaml")
    , ("OTEL_FILE_MAX_SIZE_BYTES", "0")
    ]
  let rc := parseEnv compound
  checkEq h "CFG17 fixed warning order across processing stages"
    rc.warnings
    [ mkWarning .invalidBool "OTEL_SDK_DISABLED" "maybe"
        "OTEL_SDK_DISABLED: invalid boolean 'maybe'; using false"
    , mkWarning .unsupportedProtocol "OTEL_EXPORTER_OTLP_PROTOCOL" "grpc"
        "OTEL_EXPORTER_OTLP_PROTOCOL: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"
    , mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS" "bad1"
        "OTEL_EXPORTER_OTLP_HEADERS: malformed header entry 'bad1'; ignored"
    , mkWarning .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS" "=bad2"
        "OTEL_EXPORTER_OTLP_HEADERS: malformed header entry '=bad2'; ignored"
    , mkWarning .invalidDuration "OTEL_EXPORTER_OTLP_TIMEOUT" "abc"
        "OTEL_EXPORTER_OTLP_TIMEOUT: invalid millisecond duration 'abc'; using 10000"
    , mkWarning .unsupportedExporter "OTEL_TRACES_EXPORTER" "bogus"
        "OTEL_TRACES_EXPORTER: unsupported exporter 'bogus'; ignored"
    , mkWarning .conflictingExporterNone "OTEL_LOGS_EXPORTER" ""
        "OTEL_LOGS_EXPORTER: 'none' cannot be combined with other exporters; no exporters enabled"
    , mkWarning .invalidNumber "OTEL_BSP_MAX_QUEUE_SIZE" "0"
        "OTEL_BSP_MAX_QUEUE_SIZE: invalid positive integer '0'; using 2048"
    , mkWarning .invalidDuration "OTEL_METRIC_EXPORT_INTERVAL" "abc"
        "OTEL_METRIC_EXPORT_INTERVAL: invalid millisecond duration 'abc'; using 60000"
    , mkWarning .invalidSamplerArg "OTEL_TRACES_SAMPLER_ARG" "2"
        "OTEL_TRACES_SAMPLER_ARG: invalid traceidratio argument '2'; using always_on"
    , mkWarning .unsupportedConsoleFormat "OTEL_CONSOLE_FORMAT" "yaml"
        "OTEL_CONSOLE_FORMAT: unsupported console format 'yaml'; using pretty"
    , mkWarning .invalidNumber "OTEL_FILE_MAX_SIZE_BYTES" "0"
        "OTEL_FILE_MAX_SIZE_BYTES: invalid positive integer '0'; using 10000000"
    , mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "bad"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute 'bad'; ignored"
    ]
  check h "CFG17 compound sdkDisabled false" (!rc.config.sdkDisabled)
  checkEq h "CFG17 compound traces protocol"
    rc.config.traces.protocol (.unsupported "grpc")
  checkEq h "CFG17 compound logs exporters empty"
    rc.config.logs.exporters ([] : List ExporterKind)
  checkEq h "CFG17 compound batch queue fallback"
    rc.config.batch.maxQueueSize 2048
  checkEq h "CFG17 compound metric export interval fallback"
    rc.config.metricExportIntervalMs 60000
  checkEq h "CFG17 compound sampler fallback" rc.config.sampler .alwaysOn
  checkEq h "CFG17 compound console fallback"
    rc.config.console.format .pretty
  checkEq h "CFG17 compound file size fallback"
    rc.config.file.maxSizeBytes 10_000_000
  checkEq h "CFG17 compound resource attributes empty"
    rc.config.resourceAttributes ([] : Attributes)

  let r2 := parseEnv
    [ ("OTEL_TRACES_SAMPLER", "always_off")
    , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://first")
    , ("OTEL_TRACES_SAMPLER", "always_on")
    , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://second") ]
  checkEq h "CFG17 duplicate key last-wins sampler"
    r2.config.sampler .alwaysOn
  checkEq h "CFG17 duplicate key last-wins traces endpoint"
    r2.config.traces.endpoint (some "http://second/v1/traces")
  checkEq h "CFG17 duplicate key last-wins logs endpoint"
    r2.config.logs.endpoint (some "http://second/v1/logs")
  checkEq h "CFG17 duplicate key last-wins metrics endpoint"
    r2.config.metrics.endpoint (some "http://second/v1/metrics")
  checkEq h "CFG17 duplicate valid keys no warnings"
    r2.warnings ([] : List Warning)

  let r2b := parseEnv
    [("OTEL_CONSOLE_FORMAT", "yaml"), ("OTEL_CONSOLE_FORMAT", "otlp")]
  checkEq h "CFG17 duplicate console last valid wins"
    r2b.config.console.format .otlp
  checkEq h "CFG17 duplicate console last valid no warnings"
    r2b.warnings ([] : List Warning)
  let r2c := parseEnv
    [("OTEL_CONSOLE_FORMAT", "flat"), ("OTEL_CONSOLE_FORMAT", "yaml")]
  checkEq h "CFG17 duplicate console last invalid falls back"
    r2c.config.console.format .pretty
  checkEq h "CFG17 duplicate console last invalid warns once with last value"
    r2c.warnings
    [mkWarning .unsupportedConsoleFormat "OTEL_CONSOLE_FORMAT" "yaml"
      "OTEL_CONSOLE_FORMAT: unsupported console format 'yaml'; using pretty"]

  let r3a := parseEnv [("otel_sdk_disabled", "true")]
  checkEq h "CFG17 lowercase key ignored yields defaults"
    r3a.config defaultConfig
  checkEq h "CFG17 lowercase key ignored no warnings"
    r3a.warnings ([] : List Warning)
  let r3b := parseEnv [("OTEL_SDK_DISABLED", "true")]
  check h "CFG17 uppercase key recognized" r3b.config.sdkDisabled
  checkEq h "CFG17 uppercase key no warnings"
    r3b.warnings ([] : List Warning)

  let allBlank : List (String × String) :=
    [ ("OTEL_SDK_DISABLED", "")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "   ")
    , ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "")
    , ("OTEL_EXPORTER_OTLP_LOGS_PROTOCOL", "   ")
    , ("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "")
    , ("OTEL_EXPORTER_OTLP_HEADERS", "   ")
    , ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "")
    , ("OTEL_EXPORTER_OTLP_LOGS_HEADERS", "   ")
    , ("OTEL_EXPORTER_OTLP_METRICS_HEADERS", "")
    , ("OTEL_EXPORTER_OTLP_TIMEOUT", "   ")
    , ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "")
    , ("OTEL_EXPORTER_OTLP_LOGS_TIMEOUT", "   ")
    , ("OTEL_EXPORTER_OTLP_METRICS_TIMEOUT", "")
    , ("OTEL_EXPORTER_OTLP_ENDPOINT", "   ")
    , ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "")
    , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "   ")
    , ("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "")
    , ("OTEL_TRACES_EXPORTER", "   ")
    , ("OTEL_LOGS_EXPORTER", "")
    , ("OTEL_METRICS_EXPORTER", "   ")
    , ("OTEL_BSP_MAX_QUEUE_SIZE", "")
    , ("OTEL_BSP_MAX_EXPORT_BATCH_SIZE", "   ")
    , ("OTEL_BSP_SCHEDULE_DELAY", "")
    , ("OTEL_BSP_EXPORT_TIMEOUT", "   ")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "")
    , ("OTEL_METRIC_EXPORT_TIMEOUT", "   ")
    , ("OTEL_TRACES_SAMPLER", "")
    , ("OTEL_TRACES_SAMPLER_ARG", "   ")
    , ("OTEL_CONSOLE_FORMAT", "")
    , ("OTEL_FILE_PATH", "   ")
    , ("OTEL_FILE_MAX_SIZE_BYTES", "")
    , ("OTEL_FILE_MAX_SEGMENTS", "   ")
    , ("OTEL_RESOURCE_ATTRIBUTES", "")
    , ("OTEL_SERVICE_NAME", "   ")
    ]
  let r4 := parseEnv allBlank
  checkEq h "CFG17 all empty/whitespace variables yield defaults"
    r4.config defaultConfig
  checkEq h "CFG17 all empty/whitespace variables yield no warnings"
    r4.warnings ([] : List Warning)

  let _ : IO ParseResult := Otel.Config.fromEnvironment

  let detEnv : List (String × String) :=
    [ ("OTEL_SDK_DISABLED", "maybe")
    , ("OTEL_EXPORTER_OTLP_HEADERS", "bad,ok=1")
    , ("OTEL_TRACES_SAMPLER", "traceidratio")
    , ("OTEL_TRACES_SAMPLER_ARG", "2")
    , ("OTEL_CONSOLE_FORMAT", "yaml")
    , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://det:4318")
    ]
  let d1 := parseEnv detEnv
  let d2 := parseEnv detEnv
  check h "CFG17 repeated parse yields equal ParseResult" (d1 == d2)
  checkEq h "CFG17 repeated parse yields equal config" d1.config d2.config
  checkEq h "CFG17 repeated parse yields equal ordered warnings"
    d1.warnings d2.warnings
  checkEq h "CFG17 determinism sample warning count"
    d1.warnings.length 4

/-! PC1 — `http/protobuf` acceptance, overrides, and unsupported protocol warning. -/

private def checkPc1 (h : Harness) : IO Unit := do
  let signalsOf (c : Otel.Config) :
      List (String × Otel.SignalConfig) :=
    [ ("traces", c.traces), ("logs", c.logs), ("metrics", c.metrics) ]
  let checkAcceptedAll (label : String) (r : ParseResult) : IO Unit := do
    checkEq h s!"PC1 {label} no warnings" r.warnings ([] : List Warning)
    for (sigLabel, sig) in signalsOf r.config do
      check h s!"PC1 {label} {sigLabel} protocol accepted non-json"
        (acceptedNonJson sig.protocol) s!"protocol was {reprStr sig.protocol}"
      check h s!"PC1 {label} {sigLabel} protocol is not httpJson"
        (sig.protocol != .httpJson) s!"protocol was {reprStr sig.protocol}"
      checkEq h s!"PC1 {label} {sigLabel} exporters"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"PC1 {label} {sigLabel} enabled" sig.enabled
  for (label, raw) in
      ([("plain", "http/protobuf"), ("trimmed mixed case", "  HTTP/Protobuf  ")] :
        List (String × String)) do
    let r := parseEnv
      [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
       ("OTEL_EXPORTER_OTLP_PROTOCOL", raw)]
    checkAcceptedAll s!"generic {label}" r

  let sigVars : List (String × String) :=
    [ ("traces", "OTEL_EXPORTER_OTLP_TRACES_PROTOCOL")
    , ("logs", "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL")
    , ("metrics", "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL") ]
  for (sigName, varName) in sigVars do
    let r := parseEnv
      [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
       ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json"),
       (varName, "  HTTP/Protobuf  ")]
    checkEq h s!"PC1 {varName} override no warnings"
      r.warnings ([] : List Warning)
    for (sigLabel, sig) in signalsOf r.config do
      if sigLabel == sigName then
        check h s!"PC1 {varName} overridden {sigLabel} protocol accepted non-json"
          (acceptedNonJson sig.protocol) s!"protocol was {reprStr sig.protocol}"
        check h s!"PC1 {varName} overridden {sigLabel} protocol is not httpJson"
          (sig.protocol != .httpJson) s!"protocol was {reprStr sig.protocol}"
      else
        checkEq h s!"PC1 {varName} inheriting {sigLabel} protocol is httpJson"
          sig.protocol .httpJson
      checkEq h s!"PC1 {varName} {sigLabel} exporters"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"PC1 {varName} {sigLabel} enabled" sig.enabled

  for (sigName, varName) in sigVars do
    let r := parseEnv
      [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
       ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf"),
       (varName, "http/json")]
    checkEq h s!"PC1 generic protobuf plus {varName} json no warnings"
      r.warnings ([] : List Warning)
    for (sigLabel, sig) in signalsOf r.config do
      if sigLabel == sigName then
        checkEq h s!"PC1 generic protobuf plus {varName} overridden {sigLabel} is httpJson"
          sig.protocol .httpJson
      else
        check h s!"PC1 generic protobuf plus {varName} other {sigLabel} accepted non-json"
          (acceptedNonJson sig.protocol) s!"protocol was {reprStr sig.protocol}"
      checkEq h s!"PC1 generic protobuf plus {varName} {sigLabel} exporters"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"PC1 generic protobuf plus {varName} {sigLabel} enabled" sig.enabled

    let r2 := parseEnv
      [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
       ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json"),
       (varName, "http/protobuf")]
    checkEq h s!"PC1 generic json plus {varName} protobuf no warnings"
      r2.warnings ([] : List Warning)
    for (sigLabel, sig) in signalsOf r2.config do
      if sigLabel == sigName then
        check h s!"PC1 generic json plus {varName} overridden {sigLabel} accepted non-json"
          (acceptedNonJson sig.protocol) s!"protocol was {reprStr sig.protocol}"
        check h s!"PC1 generic json plus {varName} overridden {sigLabel} not httpJson"
          (sig.protocol != .httpJson) s!"protocol was {reprStr sig.protocol}"
      else
        checkEq h s!"PC1 generic json plus {varName} other {sigLabel} is httpJson"
          sig.protocol .httpJson
      checkEq h s!"PC1 generic json plus {varName} {sigLabel} exporters"
        sig.exporters ([.otlp] : List ExporterKind)
      check h s!"PC1 generic json plus {varName} {sigLabel} enabled" sig.enabled

  let expectedGrpcWarning (varName : String) : Warning :=
    mkWarning .unsupportedProtocol varName "grpc"
      s!"{varName}: unsupported protocol 'grpc'; OTLP disabled (supported: http/json, http/protobuf)"
  let r3 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")]
  checkEq h "PC1 unsupported grpc exact new warning"
    r3.warnings [expectedGrpcWarning "OTEL_EXPORTER_OTLP_PROTOCOL"]
  for (sigLabel, sig) in signalsOf r3.config do
    checkEq h s!"PC1 unsupported grpc {sigLabel} protocol"
      sig.protocol (.unsupported "grpc")
    checkEq h s!"PC1 unsupported grpc {sigLabel} exporters empty"
      sig.exporters ([] : List ExporterKind)
    check h s!"PC1 unsupported grpc {sigLabel} disabled" (!sig.enabled)

  let r4 := parseEnv
    [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://e:4318"),
     ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc"),
     ("OTEL_TRACES_EXPORTER", "console"),
     ("OTEL_LOGS_EXPORTER", "file"),
     ("OTEL_METRICS_EXPORTER", "flat")]
  checkEq h "PC1 unsupported grpc preserves non-otlp exporters: only protocol warning"
    r4.warnings [expectedGrpcWarning "OTEL_EXPORTER_OTLP_PROTOCOL"]
  checkEq h "PC1 unsupported grpc preserves console exporter"
    r4.config.traces.exporters ([.console] : List ExporterKind)
  check h "PC1 unsupported grpc console signal enabled" r4.config.traces.enabled
  checkEq h "PC1 unsupported grpc preserves file exporter"
    r4.config.logs.exporters ([.file] : List ExporterKind)
  check h "PC1 unsupported grpc file signal enabled" r4.config.logs.enabled
  checkEq h "PC1 unsupported grpc preserves flat exporter"
    r4.config.metrics.exporters ([.flat] : List ExporterKind)
  check h "PC1 unsupported grpc flat signal enabled" r4.config.metrics.enabled

  let r5 := parseEnv
    [("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc"),
     ("OTEL_TRACES_EXPORTER", "otlp")]
  checkEq h "PC1 unsupported grpc no endpoint keeps only protocol warning"
    r5.warnings [expectedGrpcWarning "OTEL_EXPORTER_OTLP_PROTOCOL"]
  checkEq h "PC1 unsupported grpc no endpoint otlp removed"
    r5.config.traces.exporters ([] : List ExporterKind)
  check h "PC1 unsupported grpc no endpoint traces disabled"
    (!r5.config.traces.enabled)

def checkConfig (h : Harness) : IO Unit := do
  checkCfg1 h
  checkCfg2 h
  checkCfg3 h
  checkCfg4 h
  checkCfg5 h
  checkCfg6 h
  checkCfg7 h
  checkCfg8 h
  checkCfg9 h
  checkCfg10 h
  checkCfg11 h
  checkCfg12 h
  checkCfg13 h
  checkCfg14 h
  checkCfg15 h
  checkCfg16 h
  checkCfg17 h
  checkPc1 h

end OtelTest
