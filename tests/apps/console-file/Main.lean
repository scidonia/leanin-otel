import Otel
import Otel.Install

/-!
Console/file-only final application fixture.

Reads standard `OTEL_*` environment variables through `Otel.Install.installFromEnvironment`
with the default `Options` (no OTLP backend linked), emits one deterministic trace span and
one log record through the installed bundle, then flushes and shuts down.
-/

open Otel

def main : IO Unit := do
  let telemetry ← Otel.Install.installFromEnvironment
  let span ← telemetry.tracer.startSpan "console-file-app.span"
    (kind := .internal)
    (attributes := [("app.name", Value.string "console-file-app")])
  span.recordAttribute "app.operation" (Value.string "emit")
  Logger.info telemetry.logger (Value.string "console-file-app.log")
    [("app.name", Value.string "console-file-app")]
  span.endSpan
  telemetry.flush
  telemetry.shutdown
