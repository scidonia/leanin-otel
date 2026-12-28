module

public import Otel.Config
public import Otel.Data
public import Otel.Conventions
public import Otel.Value

public section

namespace Otel

namespace Resource

private def isAsciiWhitespace (c : Char) : Bool :=
  let n := c.toNat
  n == 32 || n == 9 || n == 10 || n == 13 || n == 11 || n == 12

private def dropWhileAsciiWhitespace : List Char → List Char
  | c :: rest => if isAsciiWhitespace c then dropWhileAsciiWhitespace rest else c :: rest
  | [] => []

private def trimAscii (s : String) : String :=
  let chars := s.toList.reverse |> dropWhileAsciiWhitespace |> List.reverse
    |> dropWhileAsciiWhitespace
  String.ofList chars

private def lastPathComponent (s : String) : String :=
  let rec takeRev : List Char → List Char
    | c :: rest => if c == '/' || c == '\\' then [] else c :: takeRev rest
    | [] => []
  String.ofList (takeRev s.toList.reverse).reverse

/-- Derive the default `service.name` from an optional process name. -/
def defaultServiceName (processName : Option String := none) : String :=
  match processName with
  | none => "unknown_service"
  | some name =>
      let base := lastPathComponent (trimAscii name)
      if base.isEmpty then "unknown_service" else "unknown_service:" ++ base

/-- Build a resource with the resolved service name, fixed SDK attributes, and user attributes. -/
def build (config : Config) (processName : Option String := none) : Resource :=
  let effectiveServiceName := config.serviceName.getD (defaultServiceName processName)
  let fixed : Attributes :=
    [ (Conventions.serviceName, Value.string effectiveServiceName)
    , (Conventions.telemetrySdkName, Value.string "leanin-otel")
    , (Conventions.telemetrySdkLanguage, Value.string "lean")
    , (Conventions.telemetrySdkVersion, Value.string "0.1.0") ]
  let isReserved (key : String) : Bool :=
    key == Conventions.serviceName
      || key == Conventions.telemetrySdkName
      || key == Conventions.telemetrySdkLanguage
      || key == Conventions.telemetrySdkVersion
  let userAttributes := config.resourceAttributes.filter (fun entry => !isReserved entry.1)
  { attributes := fixed ++ userAttributes }

/-- Build a resource from the process environment, preserving configuration warnings. -/
def fromEnvironment (processName : Option String := none) : IO (Resource × List Warning) := do
  let result ← Config.fromEnvironment
  pure (build result.config processName, result.warnings)

end Resource

end Otel
