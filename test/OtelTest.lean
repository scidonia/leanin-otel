import OtelTest.Foundation
import OtelTest.Conventions

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions)
  ]
