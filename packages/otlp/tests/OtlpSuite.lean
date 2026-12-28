import OtelTest.Foundation
import OtelTest.OtlpHttp
import OtelTest.Collector
import OtelTest.E2E
import OtelTest.Backend
import OtelTest.Install
import OtelTest.Console
import OtelTest.Protobuf

open OtelTest

def main : IO UInt32 :=
  runAll [
    ("otlphttp", checkOtlpHttp),
    ("collector", checkCollector),
    ("e2e", checkE2E),
    ("backend", checkBackend),
    ("install", checkInstall),
    ("console", checkConsole),
    ("protobuf", checkProtobuf)
  ]
