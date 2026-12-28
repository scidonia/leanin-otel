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
import OtelTest.OtlpHttp
import OtelTest.Console
import OtelTest.File
import OtelTest.LeanIn
import OtelTest.Install
import OtelTest.Collector
import OtelTest.E2E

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
    ("metrics", checkMetrics),
    ("otlphttp", checkOtlpHttp),
    ("console", checkConsole),
    ("file", checkFile),
    ("leanin", checkLeanIn),
    ("install", checkInstall),
    ("collector", checkCollector),
    ("e2e", checkE2E)
  ]
