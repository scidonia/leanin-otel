import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Export
import OtelTest.Testing
import OtelTest.Otlp
import OtelTest.Config
import OtelTest.Resource
import OtelTest.OtlpHttp
import OtelTest.Console
import OtelTest.File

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
    ("otlphttp", checkOtlpHttp),
    ("console", checkConsole),
    ("file", checkFile)
  ]
