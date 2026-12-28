import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Config

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions),
    ("config", checkConfig)
  ]
