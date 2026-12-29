import Otel
import Otel.Install
import Otel.Otlp.Backends

/-!
All-OTLP final application fixture.

Reads standard `OTEL_*` environment variables through `Otel.Install.installFromEnvironment`
with `Options.otlpBackends := Otel.Otlp.backends`, emits one deterministic trace span through
the installed bundle, then flushes and shuts down. Install and export failures make the process
exit nonzero.
-/

open Otel

private def installFailed (warnings : List Otel.Install.InstallWarning) : Bool :=
  warnings.any fun warning =>
    match warning with
    | .config _ => true
    | .exporterRefused _ _ => true
    | .unsupportedProtocol _ _ => true
    | .unlinkedProtocol _ _ => true
    | .sdkDisabled => false
    | .noExporter _ => false

def main : IO UInt32 := do
  let failures ← IO.mkRef (0 : Nat)
  let reporter : ErrorReporter := fun failure => do
    defaultErrorReporter failure
    failures.modify (· + 1)
  let outcome : Except String Unit ←
    try
      let telemetry ← Otel.Install.installFromEnvironment
        { otlpBackends := Otel.Otlp.backends
          errorReporter := reporter }
      let installBad := installFailed telemetry.warnings
      try
        let span ← telemetry.tracer.startSpan "all-otlp-app.span"
          (kind := .internal)
          (attributes := [("app.name", Value.string "all-otlp-app")])
        span.recordAttribute "app.operation" (Value.string "emit")
        span.endSpan
        telemetry.flush
      finally
        telemetry.shutdown
      if installBad then
        pure (.error "install reported a configuration or exporter failure")
      else
        pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .error detail =>
      IO.eprintln s!"all-otlp-app failure: {detail}"
      pure 1
  | .ok () =>
      let count ← failures.get
      if count == 0 then pure 0
      else
        IO.eprintln s!"all-otlp-app failure: {count} export failure(s)"
        pure 1
