import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Export
import OtelTest.Testing
import OtelTest.Otlp
import OtelTest.Config
import OtelTest.Resource
import OtelTest.Metrics

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions),
    ("export", checkExport),
    ("testing", checkTesting),
    ("otlp", checkOtlp),
    ("config", checkConfig),
    ("resource", checkResource),
    ("metrics", checkMetrics)
  ]
