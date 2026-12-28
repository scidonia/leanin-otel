import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Config
import OtelTest.Resource

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions),
    ("config", checkConfig),
    ("resource", checkResource)
  ]
