import OtelTest.Foundation
import OtelTest.Conventions
import OtelTest.Export
import OtelTest.Testing

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("foundation", checkFoundation),
    ("conventions", checkConventions),
    ("export", checkExport),
    ("testing", checkTesting)
  ]
