import OtelTest.Foundation
import Otel
import Otel.Tracer.Provider
import Otel.Log.Provider
import Otel.Metrics.Provider
import Otel.Export
import Otel.Install

namespace OtelTest

private def trimStr (s : String) : String :=
  (s.trimAscii).toString

private def readIfPresent? (p : System.FilePath) : IO (Option String) := do
  if ← System.FilePath.pathExists p then
    pure (some (← IO.FS.readFile p))
  else
    pure none

private def repoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def words (s : String) : List String :=
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map trimStr |>.filter
    (fun w => !w.isEmpty)

private def importTarget? (line : String) : Option String :=
  match words line with
  | "import" :: m :: _ => some m
  | "public" :: "import" :: m :: _ => some m
  | "private" :: "import" :: m :: _ => some m
  | "meta" :: "import" :: m :: _ => some m
  | "public" :: "meta" :: "import" :: m :: _ => some m
  | _ => none

private def lineImports (content : String) : List String :=
  (content.splitOn "\n").flatMap fun line =>
    match importTarget? line with
    | none => []
    | some m => [m]

private def isForbiddenImportTarget (m : String) : Bool :=
  m == "Otel.Install" || m == "Otel.Export" || m.startsWith "Otel.Export." ||
    m == "Otel.Otlp" || m == "Otel.Json" || m == "Otel.Config" ||
    m == "Otel.Resource" || m == "Otel.Testing" ||
    m == "Lean" || m.startsWith "Lean."

private def sampleContext : Otel.SpanContext :=
  { traceId := ⟨0x0123456789abcdef, 0xfedcba9876543210⟩
    spanId := ⟨0x0102030405060708⟩
    flags := 0x01
    traceState := "vendor=value,other=1" }

private def sampleTraceparent : String :=
  "00-0123456789abcdeffedcba9876543210-0102030405060708-01"

private def checkApiRoot (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "packages" / "api" / "Otel.lean") with
  | none =>
      check h "AS1 API root packages/api/Otel.lean exists and is nonempty" false
        "missing file"
  | some content =>
      check h "AS1 API root packages/api/Otel.lean exists and is nonempty"
        (content.length > 0)
      let imports := lineImports content
      let expected := [
        "Otel.Value", "Otel.TraceContext", "Otel.Clock", "Otel.Data",
        "Otel.Conventions", "Otel.Span", "Otel.Tracer", "Otel.Log",
        "Otel.Metrics", "Otel.LeanIn"
      ]
      let missing := expected.filter (fun m => !(imports.contains m))
      checkEq h "AS1 API root publicly imports every API module" missing []
      let notPublic := expected.filter (fun m =>
        !((content.splitOn "\n").any (fun line =>
          trimStr line == s!"public import {m}")))
      checkEq h "AS1 API root imports every API module via public import"
        notPublic []
      let forbidden := imports.filter isForbiddenImportTarget
      check h "AS1 API root omits exporter, Install, Config, Resource, Json, Otlp and Testing imports"
        forbidden.isEmpty (String.intercalate ", " forbidden)

private def checkApiFiles (h : Harness) (root : System.FilePath) : IO Unit := do
  let apiModules := ["Span", "Tracer", "Log", "Metrics", "LeanIn"]
  for m in apiModules do
    let rel := s!"packages/api/Otel/{m}.lean"
    let path := root / "packages" / "api" / "Otel" / (m ++ ".lean")
    match ← readIfPresent? path with
    | none =>
        check h s!"AS2 API module {rel} exists and is nonempty" false "missing file"
    | some content =>
        check h s!"AS2 API module {rel} exists and is nonempty" (content.length > 0)
  let leaninModules := ["Context", "Propagate", "Span", "Pinned", "Service"]
  for m in leaninModules do
    let rel := s!"packages/api/Otel/LeanIn/{m}.lean"
    let path := root / "packages" / "api" / "Otel" / "LeanIn" / (m ++ ".lean")
    match ← readIfPresent? path with
    | none =>
        check h s!"AS2 API module {rel} exists and is nonempty" false "missing file"
    | some content =>
        check h s!"AS2 API module {rel} exists and is nonempty" (content.length > 0)
  let duplicates : List (String × System.FilePath) := [
    ("Otel.lean", root / "Otel.lean"),
    ("Otel/Span.lean", root / "Otel" / "Span.lean"),
    ("Otel/Tracer.lean", root / "Otel" / "Tracer.lean"),
    ("Otel/Log.lean", root / "Otel" / "Log.lean"),
    ("Otel/Metrics.lean", root / "Otel" / "Metrics.lean"),
    ("Otel/LeanIn.lean", root / "Otel" / "LeanIn.lean"),
    ("Otel/LeanIn/Context.lean", root / "Otel" / "LeanIn" / "Context.lean"),
    ("Otel/LeanIn/Propagate.lean", root / "Otel" / "LeanIn" / "Propagate.lean"),
    ("Otel/LeanIn/Span.lean", root / "Otel" / "LeanIn" / "Span.lean"),
    ("Otel/LeanIn/Pinned.lean", root / "Otel" / "LeanIn" / "Pinned.lean"),
    ("Otel/LeanIn/Service.lean", root / "Otel" / "LeanIn" / "Service.lean")
  ]
  for (rel, path) in duplicates do
    let present ← System.FilePath.pathExists path
    check h s!"AS2 root duplicate {rel} is absent" (!present)
  match ← readIfPresent? (root / "packages" / "api" / "Otel" / "Value.lean") with
  | none =>
      check h "AS2 control: API module Otel/Value.lean is readable and nonempty" false
        "missing file"
  | some content =>
      check h "AS2 control: API module Otel/Value.lean is readable and nonempty"
        (content.length > 0)
  match ← readIfPresent? (root / "Otel" / "Export.lean") with
  | none =>
      check h "AS2 control: root Otel/Export.lean is readable and nonempty" false
        "missing file"
  | some content =>
      check h "AS2 control: root Otel/Export.lean is readable and nonempty"
        (content.length > 0)

private def checkW3c (h : Harness) : IO Unit := do
  let ctx := sampleContext
  checkEq h "AS3 W3C traceparent formats lowercase"
    (Otel.SpanContext.formatTraceparent? ctx) (some sampleTraceparent)
  checkEq h "AS3 W3C format? produces traceparent and canonical tracestate"
    (Otel.SpanContext.format? ctx) (some (sampleTraceparent, "vendor=value,other=1"))
  match Otel.SpanContext.parse? sampleTraceparent "vendor=value,other=1" with
  | none =>
      check h "AS3 W3C parse? accepts valid traceparent and tracestate" false "none"
  | some parsed =>
      check h "AS3 W3C parse? accepts valid traceparent and tracestate" true
      checkEq h "AS3 W3C round-trip traceId" parsed.traceId ctx.traceId
      checkEq h "AS3 W3C round-trip spanId" parsed.spanId ctx.spanId
      checkEq h "AS3 W3C round-trip flags" parsed.flags ctx.flags
      checkEq h "AS3 W3C round-trip tracestate" parsed.traceState ctx.traceState
      checkEq h "AS3 W3C round-trip whole context" parsed ctx
  checkEq h "AS3 W3C invalid context does not format"
    (Otel.SpanContext.format? Otel.SpanContext.invalid)
    (none : Option (String × String))
  checkEq h "AS3 W3C parse rejects uppercase trace id"
    (Otel.SpanContext.parseTraceparent?
      "00-0123456789ABCDEFFEDCBA9876543210-0102030405060708-01")
    (none : Option Otel.SpanContext)
  checkEq h "AS3 W3C parse rejects all-zero trace id"
    (Otel.SpanContext.parseTraceparent?
      "00-00000000000000000000000000000000-0102030405060708-01")
    (none : Option Otel.SpanContext)
  checkEq h "AS3 W3C parse rejects all-zero span id"
    (Otel.SpanContext.parseTraceparent?
      "00-0123456789abcdeffedcba9876543210-0000000000000000-01")
    (none : Option Otel.SpanContext)

private def checkInertHandles (h : Harness) : IO Unit := do
  let inertSpan := Otel.Span.inert
  check h "AS4 Span.inert context is invalid" (!inertSpan.context.isValid)
  checkEq h "AS4 Span.inert context is the invalid context"
    inertSpan.context Otel.SpanContext.invalid
  check h "AS4 Span.inert is non-recording" (!inertSpan.isRecording)
  let linkCtx := sampleContext
  inertSpan.recordAttribute "key" (.string "value")
  inertSpan.recordAttributes [("key", .string "value")]
  inertSpan.recordEvent "event" []
  inertSpan.recordLink linkCtx []
  inertSpan.updateName "renamed"
  inertSpan.setStatus { code := .error, message := "ignored" }
  inertSpan.recordException "type" "message" "" []
  inertSpan.endSpan
  inertSpan.endSpan
  checkEq h "AS4 Span.inert operations leave its context invalid"
    inertSpan.context Otel.SpanContext.invalid
  check h "AS4 Span.inert recording and end operations complete safely" true

  check h "AS5 Tracer.inert is marked inert" Otel.Tracer.inert.isInert
  let started ← Otel.Tracer.inert.startSpan "inert"
  check h "AS5 Tracer.inert.startSpan returns a non-recording span"
    (!started.isRecording)
  checkEq h "AS5 Tracer.inert.startSpan returns an invalid context"
    started.context Otel.SpanContext.invalid
  started.endSpan

  let logger := Otel.Logger.noop
  check h "AS6 Logger.noop has no export queue" logger.queue.isNone
  logger.trace (.string "trace")
  logger.debug (.string "debug")
  logger.log .info (.string "log")
  logger.info (.string "info")
  logger.warn (.string "warn")
  logger.error (.string "error")
  logger.fatal (.string "fatal")
  check h "AS6 Logger.noop log methods complete safely" true

  let meter := Otel.Meter.inert
  let counter ← meter.counter "counter" {}
  counter.add 1.5 []
  counter.addInt 2 []
  let upDown ← meter.upDownCounter "updown" {}
  upDown.add (-1.0) []
  upDown.addInt (-2) []
  let gauge ← meter.gauge "gauge" {}
  gauge.recordFloat 2.5 []
  gauge.recordInt 3 []
  let histogram ← meter.histogram "histogram" {}
  histogram.record 4.25 []
  check h "AS7 Meter.inert instruments record safely without I/O" true

private def checkLeanInSurface (h : Harness) : IO Unit := do
  let ctx := sampleContext
  let tc := Otel.LeanIn.toTraceContext ctx
  checkEq h "AS8 LeanIn toTraceContext traceIdHi" tc.traceIdHi ctx.traceId.hi
  checkEq h "AS8 LeanIn toTraceContext traceIdLo" tc.traceIdLo ctx.traceId.lo
  checkEq h "AS8 LeanIn toTraceContext spanId" tc.spanId ctx.spanId.value
  checkEq h "AS8 LeanIn toTraceContext flags" tc.flags ctx.flags
  checkEq h "AS8 LeanIn toTraceContext traceState" tc.traceState ctx.traceState
  checkEq h "AS8 LeanIn ofTraceContext round-trips whole context"
    (Otel.LeanIn.ofTraceContext tc) ctx
  let headers := Otel.LeanIn.injectSpanContext ctx
  checkEq h "AS8 LeanIn injectSpanContext emits traceparent and tracestate pairs"
    headers [("traceparent", sampleTraceparent), ("tracestate", "vendor=value,other=1")]
  let lookup : String → Option String := fun name =>
    (headers.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)
  checkEq h "AS8 LeanIn extractSpanContext round-trips injected headers"
    (Otel.LeanIn.extractSpanContext lookup) (some ctx)
  match Otel.LeanIn.extractSpanContext lookup with
  | none =>
      check h "AS8 LeanIn round-trip binds traceId, spanId, flags and tracestate"
        false "none"
  | some extracted =>
      check h "AS8 LeanIn round-trip binds traceId, spanId, flags and tracestate"
        (extracted.traceId == ctx.traceId && extracted.spanId == ctx.spanId &&
          extracted.flags == ctx.flags && extracted.traceState == ctx.traceState)
        s!"extracted: {reprStr extracted}"
  checkEq h "AS8 LeanIn extractSpanContext rejects missing headers"
    (Otel.LeanIn.extractSpanContext (fun _ => none))
    (none : Option Otel.SpanContext)
  let upperTp := "00-0123456789ABCDEFFEDCBA9876543210-0102030405060708-01"
  checkEq h "AS8 LeanIn extractSpanContext rejects uppercase traceparent"
    (Otel.LeanIn.extractSpanContext (fun name =>
      if name == "traceparent" then some upperTp else none))
    (none : Option Otel.SpanContext)
  checkEq h "AS8 LeanIn invalid context injects no headers"
    (Otel.LeanIn.injectSpanContext Otel.SpanContext.invalid)
    ([] : List (String × String))

private def checkRootSdkFiles (h : Harness) (root : System.FilePath) : IO Unit := do
  let files : List (String × System.FilePath) := [
    ("Otel/Tracer/Provider.lean", root / "Otel" / "Tracer" / "Provider.lean"),
    ("Otel/Log/Provider.lean", root / "Otel" / "Log" / "Provider.lean"),
    ("Otel/Metrics/Provider.lean", root / "Otel" / "Metrics" / "Provider.lean"),
    ("Otel/Export.lean", root / "Otel" / "Export.lean"),
    ("Otel/Install.lean", root / "Otel" / "Install.lean")
  ]
  for (rel, path) in files do
    match ← readIfPresent? path with
    | none =>
        check h s!"AS9 root SDK module {rel} exists and is nonempty" false "missing file"
    | some content =>
        check h s!"AS9 root SDK module {rel} exists and is nonempty" (content.length > 0)

private def checkRootLayout (h : Harness) (root : System.FilePath) : IO Unit := do
  let movedOut := [
    ("Otel/Otlp/Protobuf.lean", root / "Otel" / "Otlp" / "Protobuf.lean"),
    ("Otel/Export/Http.lean", root / "Otel" / "Export" / "Http.lean"),
    ("Otel/Export/Http/Types.lean", root / "Otel" / "Export" / "Http" / "Types.lean"),
    ("Otel/Export/Http/TransportStd.lean",
      root / "Otel" / "Export" / "Http" / "TransportStd.lean"),
    ("Otel/Export/Transport.lean", root / "Otel" / "Export" / "Transport.lean"),
    ("Otel/Export/OtlpHttp.lean", root / "Otel" / "Export" / "OtlpHttp.lean"),
    ("Otel/Export/OtlpHttpBackend.lean",
      root / "Otel" / "Export" / "OtlpHttpBackend.lean")
  ]
  for (rel, path) in movedOut do
    check h s!"AS13 moved root module {rel} is absent" (!(← path.pathExists))
  let movedIn := [
    "packages/otlp/Otel/Otlp/Protobuf.lean",
    "packages/otlp/Otel/Otlp/Backends.lean",
    "packages/otlp/Otel/Export/Http.lean",
    "packages/otlp/Otel/Export/Http/Types.lean",
    "packages/otlp/Otel/Export/Http/TransportStd.lean",
    "packages/otlp/Otel/Export/Transport.lean",
    "packages/otlp/Otel/Export/OtlpHttp.lean",
    "packages/otlp/Otel/Export/OtlpHttpBackend.lean",
    "packages/otlp/Otel/Grpc/Endpoint.lean",
    "packages/otlp/Otel/Grpc/Client.lean",
    "packages/otlp/Otel/Grpc/Exporter.lean",
    "packages/otlp/Otel/Grpc/Backend.lean"
  ]
  for rel in movedIn do
    let path := root / rel
    match ← readIfPresent? path with
    | none => check h s!"AS13 moved package module {rel} exists" false "missing file"
    | some content =>
        check h s!"AS13 moved package module {rel} exists and is nonempty"
          (content.length > 0)
  match ← readIfPresent? (root / "lakefile.lean") with
  | none => check h "AS13 root lakefile.lean readable" false "missing file"
  | some content =>
      check h "AS13 root lakefile omits HTTP/transport requirements and moved globs"
        (!(content.contains "require http") &&
          !(content.contains "transport-std") &&
          !(content.contains "Otel.Otlp.Protobuf") &&
          !(content.contains "andSubmodules `Otel.Export"))
        "root lakefile still names removed dependencies or globs"
      check h "AS13 root lakefile keeps Otel.Otlp JSON module"
        (content.contains ".one `Otel.Otlp")
  match ← readIfPresent? (root / "Otel" / "Otlp.lean") with
  | none => check h "AS13 root Otel/Otlp.lean readable" false "missing file"
  | some content =>
      check h "AS13 root Otel/Otlp.lean omits Protobuf import"
        (!(content.contains "Otel.Otlp.Protobuf"))
  match ← readIfPresent? (root / "test" / "lakefile.toml") with
  | none => check h "AS13 test lakefile.toml readable" false "missing file"
  | some content =>
      check h "AS13 test lakefile.toml omits OpenSSL link args"
        (!(content.contains "-lssl") && !(content.contains "-lcrypto"))

private def checkRootProviders (h : Harness) : IO Unit := do
  let inertTracer : Otel.Tracer := Otel.TracerProvider.inert.tracer
  check h "AS10 TracerProvider.inert.tracer is marked inert" inertTracer.isInert
  let span ← inertTracer.startSpan "provider-inert"
  check h "AS10 TracerProvider.inert.tracer returns an inert span"
    (!span.isRecording && !span.context.isValid)
  span.endSpan

  let noopProvider : Otel.LoggerProvider := Otel.LoggerProvider.noop
  let noopLogger := noopProvider.logger
  check h "AS10 LoggerProvider.noop binds a logger with no queue"
    noopLogger.queue.isNone
  noopLogger.info (.string "noop")
  check h "AS10 LoggerProvider.noop logger logs safely" true

  let inertMeter : Otel.MeterProvider := Otel.MeterProvider.inert
  let counter ← inertMeter.meter.counter "counter" {}
  counter.add 1.0 []
  let upDown ← inertMeter.meter.upDownCounter "updown" {}
  upDown.addInt (-1) []
  let gauge ← inertMeter.meter.gauge "gauge" {}
  gauge.recordFloat 2.0 []
  let histogram ← inertMeter.meter.histogram "histogram" {}
  histogram.record 1.0 []
  inertMeter.collect
  inertMeter.flush
  inertMeter.shutdown
  check h "AS10 MeterProvider.inert exposes no-op instruments and lifecycle" true

  let queue ← Otel.ExportQueue.create (α := Nat) .traces
    (Otel.Exporter.noop (α := Nat) "noop")
    { capacity := 4, batchSize := 1, batchDelayMillis := 0 }
    (clock := Otel.Clock.fixed 0)
  let stats ← queue.stats
  checkEq h "AS10 root ExportQueue.create constructs a fresh queue" stats.accepted 0
  queue.shutdown
  let after ← queue.stats
  check h "AS10 root ExportQueue.create queue shuts down" after.stopped

  let telemetry ← Otel.Install.install { sdkDisabled := true }
    { warn := fun _ => pure (), clock := Otel.Clock.fixed 0 }
  check h "AS11 root Install install returns inert telemetry when SDK is disabled"
    (telemetry.isInert && telemetry.activeSignals.isEmpty &&
      telemetry.tracer.isInert && telemetry.logger.queue.isNone)
  check h "AS11 root Install reports the sdkDisabled warning"
    (telemetry.warnings.any
      (fun w => w == Otel.Install.InstallWarning.sdkDisabled))
  telemetry.flush
  telemetry.shutdown
  check h "AS11 root Install telemetry lifecycle completes safely" true

private def checkImportControl (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "Otel" / "Install.lean") with
  | none =>
      check h "AS12 control: root Otel/Install.lean is readable" false
        "missing Otel/Install.lean"
  | some content =>
      check h "AS12 control: root Otel/Install.lean is readable and nonempty"
        (content.length > 0)
      let installImports := lineImports content
      let flagged := installImports.filter isForbiddenImportTarget
      check h "AS12 control: forbidden predicate flags Otel.Config, Otel.Resource and Otel.Export in root Otel/Install.lean"
        (flagged.contains "Otel.Config" && flagged.contains "Otel.Resource" &&
          flagged.contains "Otel.Export")
        s!"flagged: {reprStr flagged}"
      check h "AS12 control: forbidden predicate allows API imports Otel.Value and Otel.Span"
        (!(isForbiddenImportTarget "Otel.Value") &&
          !(isForbiddenImportTarget "Otel.Span"))
      check h "AS12 control: forbidden predicate allows root Otel.Tracer.Provider"
        (installImports.contains "Otel.Tracer.Provider" &&
          !(flagged.contains "Otel.Tracer.Provider"))
        s!"flagged: {reprStr flagged}"

def checkApiSurface (h : Harness) : IO Unit := do
  let root ← repoRoot
  checkApiRoot h root
  checkApiFiles h root
  checkW3c h
  checkInertHandles h
  checkLeanInSurface h
  checkRootSdkFiles h root
  checkRootLayout h root
  checkRootProviders h
  checkImportControl h root

end OtelTest
