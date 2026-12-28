import Lake
open System Lake DSL

package «leanin-otel-api» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  fixedToolchain := true
  leanOptions := #[⟨`warningAsError, true⟩]

require leanin from git "https://github.com/scidonia/leanin" @ "02b5feb520ee03e2a33eef7cb38591c84be6e70a"

@[default_target]
lean_lib Otel.LeanIn where
  globs := #[
    .one `Otel,
    .one `Otel.Clock,
    .one `Otel.Conventions,
    .one `Otel.Data,
    .one `Otel.Global,
    .one `Otel.Log,
    .one `Otel.Metrics,
    .one `Otel.Observer,
    .one `Otel.Queue,
    .one `Otel.Sink,
    .one `Otel.Span,
    .one `Otel.Telemetry,
    .one `Otel.TraceContext,
    .one `Otel.Tracer,
    .one `Otel.Value,
    .andSubmodules `Otel.LeanIn
  ]
