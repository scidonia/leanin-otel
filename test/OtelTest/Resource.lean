import OtelTest.Foundation
import Otel.Resource

namespace OtelTest

open Otel

/-! Behavior contract for the public `Otel.Resource` surface. -/

private def fixed (name : String) : Attributes :=
  [ (Conventions.serviceName, Value.string name)
  , (Conventions.telemetrySdkName, Value.string "leanin-otel")
  , (Conventions.telemetrySdkLanguage, Value.string "lean")
  , (Conventions.telemetrySdkVersion, Value.string "0.1.0") ]

private def mkWarning (code : WarningCode) (varName value message : String) : Warning :=
  { code := code, «variable» := varName, value := value, message := message }

private def defaultConfig : Config := {}

/-! RES1 — Service-name precedence. -/

private def checkRes1 (h : Harness) : IO Unit := do
  let cases : List (List (String × String) × Option String × Attributes) :=
    [ ([], none, fixed "unknown_service")
    , ([], some "checkout", fixed "unknown_service:checkout")
    , ([("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing")], none, fixed "billing")
    , ([("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing")], some "worker",
        fixed "billing")
    , ([("OTEL_SERVICE_NAME", "checkout"), ("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing")],
        some "worker", fixed "checkout")
    , ([("OTEL_SERVICE_NAME", "  checkout%20api  "),
        ("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing")], none,
        fixed "checkout%20api")
    , ([("OTEL_SERVICE_NAME", "  \t "),
        ("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing")], none, fixed "billing")
    ]
  for (env, processName, expected) in cases do
    let parsed := Config.parse env
    checkEq h s!"RES1 env {env} processName {processName} attributes"
      (Resource.build parsed.config processName).attributes expected

/-! RES2 — `defaultServiceName` trimming and basename extraction. -/

private def checkRes2 (h : Harness) : IO Unit := do
  let cases : List (Option String × String) :=
    [ (none, "unknown_service")
    , (some "", "unknown_service")
    , (some "   \t ", "unknown_service")
    , (some "checkout", "unknown_service:checkout")
    , (some "/usr/bin/checkout", "unknown_service:checkout")
    , (some "C:\\Program Files\\svc\\checkout.exe", "unknown_service:checkout.exe")
    , (some "  /usr/bin/checkout  ", "unknown_service:checkout")
    , (some "a\\b/c", "unknown_service:c")
    , (some "/usr/bin/", "unknown_service")
    , (some "\\server\\share\\worker", "unknown_service:worker")
    ]
  for (processName, expected) in cases do
    checkEq h s!"RES2 defaultServiceName {processName}"
      (Resource.defaultServiceName processName) expected

/-! RES3 — Fixed telemetry SDK attributes and return type. -/

private def checkRes3 (h : Harness) : IO Unit := do
  let cases : List (Config × Option String × Attributes) :=
    [ (defaultConfig, none, fixed "unknown_service")
    , ({ defaultConfig with serviceName := some "checkout" }, none, fixed "checkout")
    , ({ defaultConfig with serviceName := some "checkout" }, some "worker",
        fixed "checkout")
    ]
  for (cfg, processName, expected) in cases do
    checkEq h s!"RES3 config {repr cfg} processName {processName} attributes"
      (Resource.build cfg processName).attributes expected

/-! RES4 — Exact attribute order and inclusion/order of user attributes. -/

private def checkRes4 (h : Harness) : IO Unit := do
  let cases : List (List (String × String) × Option String × Attributes) :=
    [ ([], none, fixed "unknown_service")
    , ([("OTEL_RESOURCE_ATTRIBUTES", "z=1,a=2,m=3,service.version=1.2.3")], none,
        fixed "unknown_service" ++
          [ ("z", Value.string "1")
          , ("a", Value.string "2")
          , ("m", Value.string "3")
          , ("service.version", Value.string "1.2.3") ])
    ]
  for (env, processName, expected) in cases do
    let parsed := Config.parse env
    checkEq h s!"RES4 env {env} attributes"
      (Resource.build parsed.config processName).attributes expected

/-! RES5 — Reserved-key omission and non-override. -/

private def checkRes5 (h : Harness) : IO Unit := do
  let cases : List (List (String × String) × Option String × Attributes) :=
    [ ([("OTEL_SERVICE_NAME", "real"),
        ("OTEL_RESOURCE_ATTRIBUTES",
          "service.name=evil,telemetry.sdk.name=fake,telemetry.sdk.language=rust,telemetry.sdk.version=9.9.9,user=kept")],
        none, fixed "real" ++ [("user", Value.string "kept")])
    , ([("OTEL_RESOURCE_ATTRIBUTES",
          "service.name=billing,user=a,telemetry.sdk.name=evil")], none,
        fixed "billing" ++ [("user", Value.string "a")])
    ]
  for (env, processName, expected) in cases do
    let parsed := Config.parse env
    checkEq h s!"RES5 env {env} attributes"
      (Resource.build parsed.config processName).attributes expected

/-! RES6 — Percent-decoding of keys and values. -/

private def checkRes6 (h : Harness) : IO Unit := do
  let env : List (String × String) :=
    [("OTEL_RESOURCE_ATTRIBUTES",
      "k%20ey=hello%20world,a=one%2Ctwo,b=x%3Dy,caf%C3%A9=%E6%97%A5%E6%9C%AC%E8%AA%9E,lower=%6a%6f%69%6e,upper=%4A%4F%49%4E")]
  let expected : Attributes :=
    fixed "unknown_service" ++
      [ ("k ey", Value.string "hello world")
      , ("a", Value.string "one,two")
      , ("b", Value.string "x=y")
      , ("café", Value.string "日本語")
      , ("lower", Value.string "join")
      , ("upper", Value.string "JOIN") ]
  let parsed := Config.parse env
  checkEq h "RES6 percent-decoded attributes"
    (Resource.build parsed.config none).attributes expected

/-! RES7 — Invalid `%` escapes and invalid UTF-8 fallback. -/

private def checkRes7 (h : Harness) : IO Unit := do
  let cases : List (List (String × String) × Option String × Attributes) :=
    [ ([("OTEL_RESOURCE_ATTRIBUTES", "pct=100%,short=%2,badhex=%2G,ok=%41")], none,
        fixed "unknown_service" ++
          [ ("pct", Value.string "100%")
          , ("short", Value.string "%2")
          , ("badhex", Value.string "%2G")
          , ("ok", Value.string "A") ])
    , ([("OTEL_RESOURCE_ATTRIBUTES", "bad=%FF,mixed=a%20%C3%28")], none,
        fixed "unknown_service" ++
          [ ("bad", Value.string "%FF")
          , ("mixed", Value.string "a%20%C3%28") ])
    ]
  for (env, processName, expected) in cases do
    let parsed := Config.parse env
    checkEq h s!"RES7 env {env} attributes"
      (Resource.build parsed.config processName).attributes expected

/-! RES8 — Malformed resource attribute warnings and passthrough. -/

private def checkRes8 (h : Harness) : IO Unit := do
  let row1 : List (String × String) := [("OTEL_RESOURCE_ATTRIBUTES", "good=1")]
  let parsed1 := Config.parse row1
  let built1 := Resource.build parsed1.config none
  checkEq h "RES8 row1 warnings unchanged from parse"
    parsed1.warnings ([] : List Warning)
  checkEq h "RES8 row1 built attributes" built1.attributes
    (fixed "unknown_service" ++ [("good", Value.string "1")])

  let row2 : List (String × String) :=
    [ ("OTEL_SDK_DISABLED", "maybe")
    , ("OTEL_RESOURCE_ATTRIBUTES", "good=1,badentry,=noKey,bad2,a=2") ]
  let expectedWarnings : List Warning :=
    [ mkWarning .invalidBool "OTEL_SDK_DISABLED" "maybe"
        "OTEL_SDK_DISABLED: invalid boolean 'maybe'; using false"
    , mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "badentry"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute 'badentry'; ignored"
    , mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "=noKey"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute '=noKey'; ignored"
    , mkWarning .invalidResourceAttribute "OTEL_RESOURCE_ATTRIBUTES" "bad2"
        "OTEL_RESOURCE_ATTRIBUTES: malformed resource attribute 'bad2'; ignored"
    ]
  let expectedAttributes : Attributes :=
    fixed "unknown_service" ++
      [ ("good", Value.string "1")
      , ("a", Value.string "2") ]
  let parsed2 := Config.parse row2
  let built2 := Resource.build parsed2.config none
  checkEq h "RES8 row2 warnings unchanged from parse"
    parsed2.warnings expectedWarnings
  checkEq h "RES8 row2 built attributes"
    built2.attributes expectedAttributes

/-! RES9 — Duplicate resource keys and reserved `service.name` resolution. -/

private def checkRes9 (h : Harness) : IO Unit := do
  let env : List (String × String) :=
    [("OTEL_RESOURCE_ATTRIBUTES",
      "z=first,a=one,m=two,a=second,service.name=first,service.name=second")]
  let parsed := Config.parse env
  let expectedResourceAttributes : Attributes :=
    [ ("z", Value.string "first")
    , ("a", Value.string "second")
    , ("m", Value.string "two")
    , ("service.name", Value.string "second") ]
  let expectedBuilt : Attributes :=
    fixed "second" ++
      [ ("z", Value.string "first")
      , ("a", Value.string "second")
      , ("m", Value.string "two") ]
  checkEq h "RES9 parsed resourceAttributes"
    parsed.config.resourceAttributes expectedResourceAttributes
  checkEq h "RES9 built attributes"
    (Resource.build parsed.config none).attributes expectedBuilt

/-! `checkResource` — run all RES scenarios. -/

def checkResource (h : Harness) : IO Unit := do
  checkRes1 h
  checkRes2 h
  checkRes3 h
  checkRes4 h
  checkRes5 h
  checkRes6 h
  checkRes7 h
  checkRes8 h
  checkRes9 h

end OtelTest
