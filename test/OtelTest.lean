import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Export
import OtelTest.Testing
import OtelTest.Otlp
import OtelTest.Config
import OtelTest.Resource
import OtelTest.Log
import OtelTest.Trace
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
    ("log", checkLog),
    ("trace", checkTrace),
    ("metrics", checkMetrics)
  ]
