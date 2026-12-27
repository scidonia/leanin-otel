import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Otlp

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions),
    ("otlp", checkOtlp)
  ]
