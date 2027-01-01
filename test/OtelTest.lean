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
import OtelTest.Console
import OtelTest.File
import OtelTest.LeanIn
import OtelTest.Install
import OtelTest.Backend
import OtelTest.Global
import OtelTest.ApiPackage
import OtelTest.ApiSurface
import OtelTest.Dependency
import OtelTest.Observer
import OtelTest.Messaging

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
    ("console", checkConsole),
    ("file", checkFile),
    ("leanin", checkLeanIn),
    ("install", checkInstall),
    ("backend", checkBackend),
    ("global", checkGlobal),
    ("apiPackage", checkApiPackage),
    ("apiSurface", checkApiSurface),
    ("dependency", checkDependency),
    ("observer", checkObserver),
    ("messaging", checkMessaging)
  ]
