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
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map trimStr |>.filter
    (fun w => !w.isEmpty)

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
  rel == "packages/api/Otel/LeanIn.lean" ||
    rel.startsWith "packages/api/Otel/LeanIn/"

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

private def stripQuotes (s : String) : String :=
  let t := trimStr s
  if t.length >= 2 && t.startsWith "\"" && t.endsWith "\"" then
    match t.splitOn "\"" with
    | _ :: v :: _ => trimStr v
    | _ => t
  else t

private def headerName (t : String) : String :=
  match (t.splitOn "[").getLast? with
  | none => t
  | some s =>
      match s.splitOn "]" with
      | n :: _ => trimStr n
      | [] => trimStr s

private def parseTomlGo (lines : List String)
    (current : Option (String × List (String × String)))
    (done : List (String × List (String × String))) :
    List (String × List (String × String)) :=
  match lines with
  | [] =>
      match current with
      | none => done.reverse
      | some cur => (cur :: done).reverse
  | line :: rest =>
      let t := trimStr line
      if t.isEmpty || t.startsWith "#" then
        parseTomlGo rest current done
      else if t.startsWith "[" && t.endsWith "]" then
        let name := headerName t
        let done' := match current with
          | none => done
          | some cur => cur :: done
        parseTomlGo rest (some (name, [])) done'
      else
        match t.splitOn "=" with
        | key :: restVal =>
            let key' := trimStr key
            let val' := stripQuotes (String.intercalate "=" restVal)
            let current' := match current with
              | none => some ("", [(key', val')])
              | some (sec, kvs) => some (sec, kvs ++ [(key', val')])
            parseTomlGo rest current' done
        | [] => parseTomlGo rest current done

private def parseToml (content : String) : List (String × List (String × String)) :=
  parseTomlGo (content.splitOn "\n") none []

private def tomlLookup (sections : List (String × List (String × String)))
    (sec key : String) : Option String :=
  sections.findSome? fun p =>
    if p.1 == sec then
      (p.2.find? (fun kv => kv.1 == key)).map (fun kv => kv.2)
    else
      none

private def tomlBlocks (sections : List (String × List (String × String)))
    (sec : String) : List (List (String × String)) :=
  (sections.filter (fun p => p.1 == sec)).map (fun p => p.2)

private def blockLookup (block : List (String × String)) (key : String) : Option String :=
  (block.find? (fun kv => kv.1 == key)).map (fun kv => kv.2)


private def checkPinnedLeanin (h : Harness) (label : String) (pkgs : List Lean.Json) :
    IO Unit := do
  match pkgs.find? (fun p => getStr? p "name" == some "leanin") with
  | none => check h s!"{label} lists leanin package" false "missing leanin"
  | some p =>
      checkEq h s!"{label} leanin type is git" (getStr? p "type") (some "git")
      checkEq h s!"{label} leanin url" (getStr? p "url") (some leaninUrl)
      checkEq h s!"{label} leanin rev" (getStr? p "rev") (some leaninRev)

private def checkInheritedCore (h : Harness) (label : String) (pkgs : List Lean.Json) :
    IO Unit := do
  match pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»") with
  | none => check h s!"{label} lists leanin-core package" false "missing leanin-core"
  | some p =>
      checkEq h s!"{label} leanin-core type is path" (getStr? p "type") (some "path")
      checkEq h s!"{label} leanin-core inherited" (getBool? p "inherited") (some true)

private def checkConsumerFiles (h : Harness) (root : System.FilePath) : IO Unit := do
  let dir := root / "test" / "api-consumer"
  match ← readIfPresent? (dir / "lakefile.toml") with
  | none =>
      check h "D1 consumer lakefile.toml exists and is nonempty" false
        "missing test/api-consumer/lakefile.toml"
  | some content =>
      check h "D1 consumer lakefile.toml exists and is nonempty" (content.length > 0)
      let sections := parseToml content
      let requires := tomlBlocks sections "require"
      checkEq h "D1 consumer lakefile declares exactly one [[require]]"
        requires.length 1
      match requires with
      | [req] =>
          checkEq h "D1 consumer requirement is named leanin-otel-api"
            (blockLookup req "name") (some "leanin-otel-api")
          checkEq h "D1 consumer requirement path is ../../packages/api"
            (blockLookup req "path") (some "../../packages/api")
      | _ =>
          match requires.find? (fun b => blockLookup b "name" == some "leanin-otel-api") with
          | none =>
              check h "D1 consumer lakefile requires leanin-otel-api" false "missing requirement"
          | some req =>
              checkEq h "D1 consumer requirement path is ../../packages/api"
                (blockLookup req "path") (some "../../packages/api")
      let reqNames := requires.filterMap (fun b => blockLookup b "name")
      check h "D1 consumer lakefile omits root, leanin, exporter and grpc requirements"
        (!(reqNames.any (fun n =>
          n == "«leanin-otel»" || n == "leanin-otel" || n == "leanin" ||
            n == "sc-http-lean" || n == "leanin-grpc" ||
            (n != "leanin-otel-api" && n.contains "export"))))
        s!"requirements: {reprStr reqNames}"
      checkEq h "D1 consumer lakefile declares warningAsError = true"
        (tomlLookup sections "leanOptions" "warningAsError") (some "true")
      checkEq h "D1 consumer lakefile declares precompileImports = true"
        (tomlLookup sections "" "precompileImports") (some "true")
      checkEq h "D1 consumer lakefile declares packagesDir"
        (tomlLookup sections "" "packagesDir")
        (some "../../packages/api/.lake/packages")
      let leanLibs := tomlBlocks sections "lean_lib"
      let libNames := leanLibs.filterMap (fun b => blockLookup b "name")
      check h "D1 consumer lakefile declares the Consumer lean_lib"
        (libNames.contains "Consumer") s!"lean_libs: {reprStr libNames}"
  for f in ["Consumer.lean", "lean-toolchain", "lake-manifest.json"] do
    match ← readIfPresent? (dir / f) with
    | none =>
        check h s!"D1 consumer {f} exists and is nonempty" false s!"missing {f}"
    | some c =>
        check h s!"D1 consumer {f} exists and is nonempty" (c.length > 0)

private def checkConsumerSource (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "test" / "api-consumer" / "Consumer.lean") with
  | none =>
      check h "D2 Consumer.lean exists and imports only Otel" false "missing Consumer.lean"
  | some content =>
      let imports := lineImports content
      checkEq h "D2 Consumer.lean import lines are exactly [Otel]"
        imports ["Otel"]
      let forbidden := imports.filter (isForbiddenApiImport "test/api-consumer/Consumer.lean")
      check h "D2 Consumer.lean imports no SDK, exporter, LeanIn or compiler module"
        forbidden.isEmpty (String.intercalate ", " forbidden)
      let required := [
        "Otel.Attributes", "Otel.Value.string", "formatTraceparent?",
        "parseTraceparent?", "Otel.LeanIn.extractSpanContext",
        "Otel.LeanIn.injectSpanContext", "Otel.LeanIn.spanContextOfLocal",
        "Otel.LeanIn.localWithSpanContext", "Otel.Span.inert",
        "Otel.Tracer.inert", "Otel.Logger.noop", "Otel.Meter.inert"
      ]
      let missing := required.filter (fun tok => !(content.contains tok))
      checkEq h "D2 Consumer.lean exercises the public API surface" missing []

private def checkConsumerManifest (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "test" / "api-consumer" / "lake-manifest.json") with
  | none =>
      check h "D3 consumer manifest exists and parses as JSON" false
        "missing test/api-consumer/lake-manifest.json"
  | some content =>
      match Lean.Json.parse content with
      | .error err =>
          check h "D3 consumer manifest parses as JSON" false err
      | .ok j =>
          check h "D3 consumer manifest parses as JSON" true
          checkEq h "D3 consumer manifest top-level name" (getStr? j "name")
            (some "otelApiConsumer")
          match getPackages? j with
          | none =>
              check h "D3 consumer manifest has packages array" false "missing packages array"
          | some pkgs =>
              let names := pkgs.filterMap (fun p => getStr? p "name")
              checkEq h "D3 consumer manifest package entries all carry names"
                names.length pkgs.length
              let expectedNames := ["«leanin-otel-api»", "leanin", "«leanin-core»"]
              check h "D3 consumer manifest packages are exactly the API package, leanin and leanin-core"
                (pkgs.length == 3 && expectedNames.all (fun n => names.contains n))
                s!"packages: {reprStr names}"
              check h "D3 consumer manifest omits root, exporter, grpc and sc-http packages"
                (!(names.any (fun n =>
                  n == "«leanin-otel»" || n == "leanin-otel" ||
                    n == "sc-http-lean" || n == "leanin-grpc" ||
                    n.contains "export")))
                s!"packages: {reprStr names}"
              match pkgs.find? (fun p => getStr? p "name" == some "«leanin-otel-api»") with
              | none =>
                  check h "D3 consumer manifest lists leanin-otel-api path package" false
                    "missing «leanin-otel-api»"
              | some p =>
                  checkEq h "D3 consumer leanin-otel-api type is path" (getStr? p "type")
                    (some "path")
                  checkEq h "D3 consumer leanin-otel-api dir" (getStr? p "dir")
                    (some "../../packages/api")
                  checkEq h "D3 consumer leanin-otel-api inherited" (getBool? p "inherited")
                    (some false)
              match pkgs.find? (fun p => getStr? p "name" == some "leanin") with
              | none =>
                  check h "D3 consumer manifest lists leanin package" false "missing leanin"
              | some p =>
                  checkEq h "D3 consumer leanin type is git" (getStr? p "type")
                    (some "git")
                  checkEq h "D3 consumer leanin url" (getStr? p "url") (some leaninUrl)
                  checkEq h "D3 consumer leanin rev" (getStr? p "rev") (some leaninRev)
                  checkEq h "D3 consumer leanin inherited" (getBool? p "inherited")
                    (some true)
              match pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»") with
              | none =>
                  check h "D3 consumer manifest lists leanin-core package" false
                    "missing «leanin-core»"
              | some p =>
                  checkEq h "D3 consumer leanin-core type is path" (getStr? p "type")
                    (some "path")
                  checkEq h "D3 consumer leanin-core inherited" (getBool? p "inherited")
                    (some true)

private def checkApiManifestBoundary (h : Harness) (root : System.FilePath) : IO Unit := do
  match ← readIfPresent? (root / "packages" / "api" / "lake-manifest.json") with
  | none =>
      check h "D4 API manifest exists and parses as JSON" false
        "missing packages/api/lake-manifest.json"
  | some content =>
      match Lean.Json.parse content with
      | .error err =>
          check h "D4 API manifest parses as JSON" false err
      | .ok j =>
          check h "D4 API manifest parses as JSON" true
          checkEq h "D4 API manifest top-level name" (getStr? j "name")
            (some "«leanin-otel-api»")
          match getPackages? j with
          | none =>
              check h "D4 API manifest has packages array" false "missing packages array"
          | some pkgs =>
              let names := pkgs.filterMap (fun p => getStr? p "name")
              checkEq h "D4 API manifest package entries all carry names"
                names.length pkgs.length
              check h "D4 API manifest packages are exactly leanin and leanin-core"
                (pkgs.length == 2 && names.contains "leanin" &&
                  names.contains "«leanin-core»")
                s!"packages: {reprStr names}"
              check h "D4 API manifest omits root, exporters, grpc and sc-http packages"
                (!(names.any (fun n =>
                  n == "«leanin-otel»" || n == "leanin-otel" ||
                    n == "sc-http-lean" || n == "leanin-grpc" ||
                    n.contains "export")))
                s!"packages: {reprStr names}"
              checkPinnedLeanin h "D4 API manifest" pkgs
              checkInheritedCore h "D4 API manifest" pkgs
              match pkgs.find? (fun p => getStr? p "name" == some "leanin") with
              | none => pure ()
              | some p =>
                  checkEq h "D4 API manifest leanin inherited" (getBool? p "inherited")
                    (some false)

private def checkApiImportClosure (h : Harness) (root : System.FilePath) : IO Unit := do
  let apiDir := root / "packages" / "api"
  if ← System.FilePath.pathExists apiDir then
    let files ← collectLeanFiles apiDir "packages/api"
    check h "D4 API source closure finds Lean modules" (!files.isEmpty)
    let mut imports : List (String × String) := []
    for (rel, path) in files do
      match ← readIfPresent? path with
      | none =>
          check h s!"D4 API source closure reads {rel}" false "missing file"
      | some c =>
          check h s!"D4 API source closure reads {rel} nonempty" (c.length > 0)
          imports := imports ++ ((lineImports c).map (fun m => (rel, m)))
    let violations := imports.filter (fun p => isForbiddenApiImport p.1 p.2)
    let rendered := violations.map (fun p => p.1 ++ ": " ++ p.2)
    check h "D4 API import closure avoids forbidden SDK, exporter, LeanIn and compiler modules"
      violations.isEmpty (String.intercalate ", " rendered)
  else
    check h "D4 API source closure finds packages/api directory" false "missing packages/api"

private def checkPackagePathEdge (h : Harness) (label : String)
    (root : System.FilePath) (rel : String) (expectedDir : String)
    (expectInherited : Option Bool) : IO Unit := do
  match ← readIfPresent? (root / rel) with
  | none =>
      check h s!"{label} exists and parses as JSON" false s!"missing {rel}"
  | some content =>
      match Lean.Json.parse content with
      | .error err =>
          check h s!"{label} parses as JSON" false err
      | .ok j =>
          check h s!"{label} parses as JSON" true
          match getPackages? j with
          | none =>
              check h s!"{label} has packages array" false "missing packages array"
          | some pkgs =>
              match pkgs.find? (fun p => getStr? p "name" == some "«leanin-otel-api»") with
              | none =>
                  check h s!"{label} lists leanin-otel-api path package" false
                    "missing «leanin-otel-api»"
              | some p =>
                  checkEq h s!"{label} leanin-otel-api type is path" (getStr? p "type")
                    (some "path")
                  checkEq h s!"{label} leanin-otel-api dir" (getStr? p "dir")
                    (some expectedDir)
                  match expectInherited with
                  | none => pure ()
                  | some b =>
                      checkEq h s!"{label} leanin-otel-api inherited" (getBool? p "inherited")
                        (some b)

private def checkControls (h : Harness) (root : System.FilePath) : IO Unit := do
  for (label, rel) in [
    ("root Otel/Install.lean", "Otel/Install.lean"),
    ("API packages/api/Otel/LeanIn.lean", "packages/api/Otel/LeanIn.lean"),
    ("root lakefile.lean", "lakefile.lean"),
    ("test lakefile.toml", "test/lakefile.toml")
  ] do
    match ← readIfPresent? (root / rel) with
    | none =>
        check h s!"D5 control: file reader finds {label}" false s!"missing {rel}"
    | some c =>
        check h s!"D5 control: file reader finds nonempty {label}" (c.length > 0)
  match ← loadJson? (root / "lake-manifest.json") with
  | none =>
      check h "D5 control: root manifest package lookup" false "unreadable root manifest"
  | some j =>
      match getPackages? j with
      | none =>
          check h "D5 control: root manifest package lookup" false "missing packages"
      | some pkgs =>
          let hasLeanin := (pkgs.find? (fun p => getStr? p "name" == some "leanin")).isSome
          let hasCore :=
            (pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»")).isSome
          check h "D5 control: root manifest lookup finds existing leanin and leanin-core"
            (hasLeanin && hasCore)
  match ← readIfPresent? (root / "Otel" / "Install.lean") with
  | none =>
      check h "D5 control: import predicate flags root Otel/Install.lean" false
        "missing Otel/Install.lean"
  | some content =>
      let flagged := (lineImports content).filter (isForbiddenApiImport "Otel/Install.lean")
      check h "D5 control: import predicate flags Otel.Config, Otel.Resource and Otel.Export in root Otel/Install.lean"
        (flagged.contains "Otel.Config" && flagged.contains "Otel.Resource" &&
          flagged.contains "Otel.Export")
        s!"flagged: {reprStr flagged}"
  check h "D5 control: import predicate accepts allowed Otel.Value and Consumer import Otel"
    (!(isForbiddenApiImport "Otel.lean" "Otel.Value") &&
      !(isForbiddenApiImport "test/api-consumer/Consumer.lean" "Otel"))
  match ← readIfPresent? (root / "test" / "api-consumer" / "Consumer.lean") with
  | none =>
      check h "D5 control: import parser finds Consumer.lean import Otel" false
        "missing Consumer.lean"
  | some content =>
      check h "D5 control: import parser finds Consumer.lean import Otel"
        ((lineImports content).contains "Otel") (reprStr (lineImports content))

def checkDependency (h : Harness) : IO Unit := do
  let root ← repoRoot
  checkConsumerFiles h root
  checkConsumerSource h root
  checkConsumerManifest h root
  checkApiManifestBoundary h root
  checkApiImportClosure h root
  checkPackagePathEdge h "D4 root manifest" root "lake-manifest.json"
    "packages/api" (some false)
  checkPackagePathEdge h "D4 test manifest" root "test/lake-manifest.json"
    "../packages/api" none
  checkControls h root

end OtelTest
