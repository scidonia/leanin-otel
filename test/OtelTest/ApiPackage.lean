import OtelTest.Foundation
import Lean.Data.Json

namespace OtelTest

private def trimStr (s : String) : String :=
  (s.trimAscii).toString

private def readIfPresent? (p : System.FilePath) : IO (Option String) := do
  if ← System.FilePath.pathExists p then
    pure (some (← IO.FS.readFile p))
  else
    pure none

private def repoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def getObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def getStr? (j : Lean.Json) (k : String) : Option String :=
  match getObj? j k with
  | none => none
  | some v =>
      match v.getStr? with
      | .ok s => some s
      | .error _ => none

private def getBool? (j : Lean.Json) (k : String) : Option Bool :=
  match getObj? j k with
  | none => none
  | some v =>
      match v with
      | Lean.Json.bool b => some b
      | _ => none

private def getPackages? (j : Lean.Json) : Option (List Lean.Json) :=
  match getObj? j "packages" with
  | none => none
  | some v =>
      match v.getArr? with
      | .ok arr => some arr.toList
      | .error _ => none

private def loadJson? (p : System.FilePath) : IO (Option Lean.Json) := do
  match ← readIfPresent? p with
  | none => pure none
  | some content =>
      match Lean.Json.parse content with
      | .ok j => pure (some j)
      | .error _ => pure none

private def leaninUrl : String := "https://github.com/scidonia/leanin"
private def leaninRev : String := "919801f4aae2acb81992d727fce05d5dc84fe33e"

private def words (s : String) : List String :=
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map trimStr |>.filter (fun w => !w.isEmpty)

private def importTarget? (line : String) : Option String :=
  match words line with
  | "import" :: m :: _ => some m
  | "public" :: "import" :: m :: _ => some m
  | "private" :: "import" :: m :: _ => some m
  | "meta" :: "import" :: m :: _ => some m
  | "public" :: "meta" :: "import" :: m :: _ => some m
  | _ => none

private def lineImports (content : String) : List String :=
  (content.splitOn "\n").flatMap fun line =>
    match importTarget? line with
    | none => []
    | some m => [m]

private def isCompilerImport (m : String) : Bool :=
  m == "Lean" || m.startsWith "Lean."

private def isLeanInImport (m : String) : Bool :=
  m == "LeanIn" || m.startsWith "LeanIn."

private def allowsLeanInImport (rel : String) : Bool :=
  rel == "packages/api/Otel/LeanIn.lean" || rel.startsWith "packages/api/Otel/LeanIn/"

private def isForbiddenApiImport (rel m : String) : Bool :=
  m == "Otel.Install" || m == "Otel.Export" || m.startsWith "Otel.Export." ||
    m == "Otel.Otlp" || m == "Otel.Json" || m == "Otel.Config" ||
    m == "Otel.Resource" || m == "Otel.Testing" ||
    isCompilerImport m || (isLeanInImport m && !allowsLeanInImport rel)

private partial def collectLeanFiles (dir : System.FilePath) (relDir : String) :
    IO (List (String × System.FilePath)) := do
  let entries ← System.FilePath.readDir dir
  let mut acc : List (String × System.FilePath) := []
  for e in entries.toList do
    let name := e.fileName
    if name != ".lake" then
      let rel := relDir ++ "/" ++ name
      let path := dir / name
      if ← System.FilePath.isDir path then
        acc := acc ++ (← collectLeanFiles path rel)
      else if name.endsWith ".lean" then
        acc := acc ++ [(rel, path)]
  pure acc

private def checkPinnedLeanin (h : Harness) (label : String) (pkgs : List Lean.Json) : IO Unit := do
  match pkgs.find? (fun p => getStr? p "name" == some "leanin") with
  | none => check h s!"{label} lists leanin package" false "missing leanin"
  | some p =>
      checkEq h s!"{label} leanin type is git" (getStr? p "type") (some "git")
      checkEq h s!"{label} leanin url" (getStr? p "url") (some leaninUrl)
      checkEq h s!"{label} leanin rev" (getStr? p "rev") (some leaninRev)
      checkEq h s!"{label} leanin inputRev" (getStr? p "inputRev") (some leaninRev)
      checkEq h s!"{label} leanin inherited" (getBool? p "inherited") (some false)

private def checkInheritedCore (h : Harness) (label : String) (pkgs : List Lean.Json) : IO Unit := do
  match pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»") with
  | none => check h s!"{label} lists leanin-core package" false "missing leanin-core"
  | some p =>
      checkEq h s!"{label} leanin-core type is path" (getStr? p "type") (some "path")
      checkEq h s!"{label} leanin-core dir" (getStr? p "dir")
        (some ".lake/packages/leanin/leanin-core")
      checkEq h s!"{label} leanin-core inherited" (getBool? p "inherited") (some true)

private def checkApiManifest (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "packages" / "api" / "lakefile.lean") with
  | none =>
      check h "API1 API lakefile exists" false "missing packages/api/lakefile.lean"
  | some c =>
      check h "API1 API lakefile exists and is nonempty" (c.length > 0)
  match ← readIfPresent? (root / "packages" / "api" / "lake-manifest.json") with
  | none =>
      check h "API1 API manifest exists and parses as JSON" false
        "missing packages/api/lake-manifest.json"
  | some content =>
      match Lean.Json.parse content with
      | .error err =>
          check h "API1 API manifest parses as JSON" false err
      | .ok j =>
          check h "API1 API manifest parses as JSON" true
          checkEq h "API1 API manifest top-level name" (getStr? j "name")
            (some "«leanin-otel-api»")
          match getPackages? j with
          | none =>
              check h "API1 API manifest has packages array" false "missing packages array"
          | some pkgs =>
              let names := pkgs.filterMap (fun p => getStr? p "name")
              checkEq h "API1 API manifest package entries all carry names"
                names.length pkgs.length
              check h "API1 API manifest has exactly leanin and leanin-core packages"
                (pkgs.length == 2 && names.contains "leanin" &&
                  names.contains "«leanin-core»")
                s!"packages: {reprStr names}"
              check h "API1 API manifest omits excluded package names"
                (!(names.any (fun n =>
                  n == "sc-http-lean" || n == "leanin-grpc" || n == "«leanin-otel»")))
                s!"packages: {reprStr names}"
              checkPinnedLeanin h "API1 API manifest" pkgs
              checkInheritedCore h "API1 API manifest" pkgs

private def checkApiModules (h : Harness) (root : System.FilePath) : IO Unit := do
  let modules := ["Value", "TraceContext", "Clock", "Data", "Conventions", "Queue"]
  for m in modules do
    match ← readIfPresent? (root / "packages" / "api" / "Otel" / (m ++ ".lean")) with
    | none =>
        check h s!"API2 API module Otel/{m}.lean exists and is nonempty" false "missing file"
    | some c =>
        check h s!"API2 API module Otel/{m}.lean exists and is nonempty" (c.length > 0)
  let moved := ["Value", "TraceContext", "Clock", "Data", "Conventions"]
  for m in moved do
    let present ← System.FilePath.pathExists (root / "Otel" / (m ++ ".lean"))
    check h s!"API2 root duplicate Otel/{m}.lean is absent" (!present)
  match ← readIfPresent? (root / "Otel" / "Export.lean") with
  | none =>
      check h "API2 control: root Otel/Export.lean is readable and nonempty" false "missing file"
  | some c =>
      check h "API2 control: root Otel/Export.lean is readable and nonempty" (c.length > 0)
  match ← readIfPresent? (root / "packages" / "api" / "Otel" / "Value.lean") with
  | none =>
      check h "API2 control: API module Otel/Value.lean is readable and nonempty" false
        "missing file"
  | some c =>
      check h "API2 control: API module Otel/Value.lean is readable and nonempty" (c.length > 0)

private def checkApiImports (h : Harness) (root : System.FilePath) : IO Unit := do
  let apiDir := root / "packages" / "api"
  let mut scanned : List (String × String) := []
  if ← System.FilePath.pathExists apiDir then
    let files ← collectLeanFiles apiDir "packages/api"
    for (rel, path) in files do
      match ← readIfPresent? path with
      | none =>
          check h s!"API3 import audit reads {rel}" false "missing file"
      | some c =>
          check h s!"API3 import audit reads {rel} nonempty" (c.length > 0)
          scanned := scanned ++ [(rel, c)]
  else
    check h "API3 import audit finds API package directory" false "missing packages/api"
  let expected := [
    "packages/api/Otel/Value.lean",
    "packages/api/Otel/TraceContext.lean",
    "packages/api/Otel/Clock.lean",
    "packages/api/Otel/Data.lean",
    "packages/api/Otel/Conventions.lean",
    "packages/api/Otel/Queue.lean"
  ]
  let scannedNames := scanned.map (fun p => p.1)
  let missing := expected.filter (fun n => !(scannedNames.any (fun x => x == n)))
  check h "API3 import audit scanned all API source modules"
    (scanned.length >= expected.length && missing.isEmpty) (reprStr missing)
  let imports : List (String × String) :=
    scanned.flatMap (fun p => (lineImports p.2).map (fun m => (p.1, m)))
  let hasImport (rel m : String) : Bool :=
    imports.any (fun p => p.1 == rel && p.2 == m)
  check h "API3 control: parser found API Data imports"
    (hasImport "packages/api/Otel/Data.lean" "Otel.Value" &&
      hasImport "packages/api/Otel/Data.lean" "Otel.TraceContext")
  check h "API3 control: parser found API Clock Std.Time import"
    (hasImport "packages/api/Otel/Clock.lean" "Std.Time")
  match ← readIfPresent? (root / "Otel" / "Install.lean") with
  | none =>
      check h "API3 control: root Otel/Install.lean readable" false "missing Otel/Install.lean"
  | some c =>
      check h "API3 control: root Otel/Install.lean readable and nonempty" (c.length > 0)
      let installImports := lineImports c
      let flagged := installImports.filter (isForbiddenApiImport "Otel/Install.lean")
      check h "API3 control: forbidden predicate flags root Otel/Install.lean Otel.Config, Otel.Resource and Otel.Export"
        (flagged.contains "Otel.Config" && flagged.contains "Otel.Resource" &&
          flagged.contains "Otel.Export")
        s!"flagged: {reprStr flagged}"
      check h "API3 control: forbidden predicate allows root Otel/Install.lean Otel.Tracer.Provider"
        (installImports.contains "Otel.Tracer.Provider" &&
          !(flagged.contains "Otel.Tracer.Provider"))
        s!"flagged: {reprStr flagged}"
  let violations := imports.filter (fun p => isForbiddenApiImport p.1 p.2)
  let rendered := violations.map (fun p => p.1 ++ ": " ++ p.2)
  check h "API3 API source imports avoid forbidden modules and compiler library"
    violations.isEmpty (String.intercalate ", " rendered)

private def checkRootManifest (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "lake-manifest.json") with
  | none =>
      check h "API4 root manifest exists and parses as JSON" false "missing lake-manifest.json"
  | some content =>
      match Lean.Json.parse content with
      | .error err =>
          check h "API4 root manifest parses as JSON" false err
      | .ok j =>
          check h "API4 root manifest parses as JSON" true
          match getPackages? j with
          | none =>
              check h "API4 root manifest has packages array" false "missing packages array"
          | some pkgs =>
              match pkgs.find? (fun p => getStr? p "name" == some "«leanin-otel-api»") with
              | none =>
                  check h "API4 root manifest lists leanin-otel-api path package" false
                    "missing «leanin-otel-api»"
              | some p =>
                  checkEq h "API4 leanin-otel-api type is path" (getStr? p "type")
                    (some "path")
                  checkEq h "API4 leanin-otel-api dir" (getStr? p "dir")
                    (some "packages/api")
                  checkEq h "API4 leanin-otel-api inherited" (getBool? p "inherited")
                    (some false)
              checkPinnedLeanin h "API4 root manifest" pkgs
              checkInheritedCore h "API4 root manifest" pkgs

private def checkControls (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← loadJson? (root / "lake-manifest.json") with
  | none =>
      check h "API5 control: root manifest JSON package lookup" false "unreadable root manifest"
  | some j =>
      match getPackages? j with
      | none =>
          check h "API5 control: root manifest JSON package lookup" false "missing packages"
      | some pkgs =>
          let hasLeanin := (pkgs.find? (fun p => getStr? p "name" == some "leanin")).isSome
          let hasCore :=
            (pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»")).isSome
          check h "API5 control: root manifest JSON lookup finds existing leanin and leanin-core"
            (hasLeanin && hasCore)
  match ← loadJson? (root / "test" / "lake-manifest.json") with
  | none =>
      check h "API5 control: test manifest parses as JSON" false "unreadable test manifest"
  | some _ =>
      check h "API5 control: test manifest parses as JSON" true
  match ← readIfPresent? (root / "Otel" / "Export.lean") with
  | none =>
      check h "API5 control: file read finds existing root Otel/Export.lean" false "missing file"
  | some c =>
      check h "API5 control: file read finds nonempty root Otel/Export.lean" (c.length > 0)
  match ← readIfPresent? (root / "packages" / "api" / "Otel" / "Data.lean") with
  | none =>
      check h "API5 control: file read finds existing API module Otel/Data.lean" false
        "missing file"
  | some c =>
      check h "API5 control: file read finds nonempty API module Otel/Data.lean" (c.length > 0)
  let knownForbidden := isForbiddenApiImport "Otel.lean" "Otel.Install" &&
    isForbiddenApiImport "Otel.lean" "Otel.Export"
  let allowed := !(isForbiddenApiImport "Otel.lean" "Otel.Value") &&
    !(isForbiddenApiImport "packages/api/Otel/Data.lean" "Otel.Value")
  check h "API5 control: forbidden predicate flags known forbidden targets and allows Otel.Value"
    (knownForbidden && allowed)

def checkApiPackage (h : Harness) : IO Unit := do
  let root ← repoRoot
  checkApiManifest h root
  checkApiModules h root
  checkApiImports h root
  checkRootManifest h root
  checkControls h root

end OtelTest
