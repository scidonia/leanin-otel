module

public import Otel.Export
import Std.Async.TCP
import Std.Async.Select
import Std.Async.Timer
import Std.Net.Addr
import Std.Time

/-!
An injectable HTTP transport seam and a default HTTP/1.1 plain-`http://` transport.

`HttpRequest` and `HttpResponse` are the transport-neutral request and response values.
`Transport` pairs a diagnostic `name` with `send`; callers may inject any implementation of
`send`. `defaultTransport` sends a request over `Std.Async.TCP` and accepts only
`http://host[:port][/path[?query]]` URLs whose host is an IPv4 literal or `localhost`
(`localhost` resolves to `127.0.0.1`). The default port is 80 and the default path is `/`.

The default transport writes a single HTTP/1.1 request:

- request line `{method} {path} HTTP/1.1`;
- exactly one `Host` header (with `:port` appended when the port is not 80), one `Content-Type`
  header (default `application/json`), one `Content-Length` header counting the UTF-8 bytes of
  the body, and one `Connection: close` header; a supplied `Content-Type` or `Host` replaces the
  default value rather than duplicating it, and supplied `Content-Length` and `Connection`
  headers are not emitted a second time;
- every other supplied header in input order;
- a blank line followed by the UTF-8 body bytes.

It reads a standard HTTP/1.1 response: status line, headers, and either a `Content-Length`
body, a chunked body, or the body up to connection close. Any HTTP status is returned as an
`HttpResponse`; transport failures return `Except.error` with a structured `ExportError` whose
`operation` is `"transport"`, whose `status` is `none`, and whose `message` names the failure
(unsupported scheme, malformed URL, unsupported host form, connection/send/read failure, or
timeout). A positive `timeoutMs` bounds the whole connect/send/receive exchange; `timeoutMs = 0`
disables the timeout. Request and response bodies are UTF-8.
-/

public section

namespace Otel.Export.Transport

/-- A transport-neutral HTTP request. -/
structure HttpRequest where
  /-- The HTTP method. -/
  method : String := "POST"
  /-- The absolute `http://` URL. -/
  url : String
  /-- Extra request headers, in the order to emit them. -/
  headers : List (String × String) := []
  /-- The UTF-8 request body. -/
  body : String := ""
  /-- Total timeout in milliseconds; `0` disables the timeout. -/
  timeoutMs : Nat := 10000
  deriving Repr, BEq, Inhabited

/-- A transport-neutral HTTP response. -/
structure HttpResponse where
  /-- The numeric HTTP status code. -/
  status : Nat
  /-- Response headers in received order. -/
  headers : List (String × String) := []
  /-- The UTF-8 response body. -/
  body : String := ""
  deriving Repr, BEq, Inhabited

/-- An injectable HTTP transport. -/
structure Transport where
  /-- Diagnostic transport name. -/
  name : String := "http"
  /-- Send one request and produce a response or a structured transport error. -/
  send : HttpRequest → IO (Except ExportError HttpResponse)

namespace Transport

/-- A parsed absolute `http://` URL. -/
private structure ParsedUrl where
  hostHeader : String
  addr : Std.Net.IPv4Addr
  port : UInt16
  path : String

private def trimAscii (s : String) : String :=
  (s.trimAscii).toString

private def transportError (message : String) (details : String := "") : ExportError :=
  { operation := "transport", message := message, details := details, status := none }

private def splitFirstChar (target : Char) : List Char → Option (List Char × List Char)
  | [] => none
  | c :: rest =>
      if c == target then some ([], rest)
      else
        match splitFirstChar target rest with
        | none => none
        | some (l, r) => some (c :: l, r)

private def isDigitChar (c : Char) : Bool :=
  let n := c.toNat
  48 <= n && n <= 57

private def parseDigits? (cs : List Char) : Option Nat :=
  if cs.isEmpty || !cs.all isDigitChar then none
  else some (cs.foldl (fun acc c => acc * 10 + (c.toNat - 48)) 0)

private def splitAuthorityPath (rest : String) : String × String :=
  let rec go : List Char → List Char → Option (List Char × List Char)
    | [], _acc => none
    | c :: cs, acc =>
        if c == '/' then some (acc.reverse, c :: cs)
        else if c == '?' then some (acc.reverse, c :: cs)
        else go cs (c :: acc)
  match go rest.toList [] with
  | none => (rest, "/")
  | some (authority, suffix) =>
      let suffixStr := String.ofList suffix
      let path := if suffixStr.startsWith "?" then "/" ++ suffixStr else suffixStr
      (String.ofList authority, path)

private def parsePort (raw : String) : Except ExportError UInt16 :=
  match parseDigits? raw.toList with
  | none => Except.error (transportError s!"malformed URL: invalid port '{raw}'")
  | some n =>
      if n >= 1 && n <= 65535 then
        Except.ok (UInt16.ofNat n)
      else
        Except.error (transportError s!"malformed URL: port out of range '{raw}'")

private def parseHost (url host : String) : Except ExportError (Std.Net.IPv4Addr × String) :=
  if host.isEmpty then
    Except.error (transportError s!"malformed URL '{url}': missing host")
  else if host.toLower == "localhost" then
    Except.ok (Std.Net.IPv4Addr.ofParts 127 0 0 1, "localhost")
  else
    match Std.Net.IPv4Addr.ofString host with
    | some addr => Except.ok (addr, host)
    | none =>
        Except.error
          (transportError s!"unsupported host '{host}' in URL '{url}'"
            "only IPv4 literals and localhost are supported")

private def parseUrl (url : String) : Except ExportError ParsedUrl := do
  let (schemeChars, afterColon) ←
    match splitFirstChar ':' url.toList with
    | none => throw (transportError s!"malformed URL '{url}': missing scheme")
    | some pair => pure pair
  let scheme := String.ofList schemeChars
  if scheme.toLower != "http" then
    throw (transportError s!"unsupported scheme '{scheme}' in URL '{url}'"
      "the default transport supports only http://")
  let afterSlashes :=
    match afterColon with
    | '/' :: '/' :: rest => String.ofList rest
    | _ => ""
  if afterSlashes.isEmpty then
    throw (transportError s!"malformed URL '{url}': expected http://")
  let (authority, path) := splitAuthorityPath afterSlashes
  if authority.isEmpty then
    throw (transportError s!"malformed URL '{url}': missing host")
  if authority.contains '@' then
    throw (transportError s!"malformed URL '{url}': userinfo is not supported")
  let (host, portResult) :=
    match authority.splitOn ":" with
    | [h] => (h, Except.ok (UInt16.ofNat 80 : UInt16))
    | [h, p] =>
        match parsePort p with
        | Except.ok port => (h, Except.ok port)
        | Except.error e => (h, Except.error e)
    | _ => (authority, Except.error (transportError s!"malformed URL '{url}': invalid authority"))
  let port ← portResult
  let (addr, hostName) ← parseHost url host
  let hostHeader :=
    if port.toNat == 80 then hostName else s!"{hostName}:{port.toNat}"
  pure { hostHeader := hostHeader, addr := addr, port := port, path := path }

private def hasChunkedEncoding (headers : List (String × String)) : Bool :=
  headers.any fun (k, v) =>
    k.toLower == "transfer-encoding" && ((v.toLower).splitOn "chunked").length > 1

private def header? (headers : List (String × String)) (name : String) : Option String :=
  let target := name.toLower
  (headers.find? (fun (k, _) => k.toLower == target)).map Prod.snd

private partial def findHeaderEndAux (data : ByteArray) (i : Nat) : Option Nat :=
  if i + 4 > data.size then none
  else if data.get! i == 13 && data.get! (i + 1) == 10 &&
      data.get! (i + 2) == 13 && data.get! (i + 3) == 10 then
    some (i + 4)
  else findHeaderEndAux data (i + 1)

private def findHeaderEnd (data : ByteArray) : Option Nat :=
  findHeaderEndAux data 0

private partial def findCrlfAux (data : ByteArray) (i : Nat) : Option Nat :=
  if i + 2 > data.size then none
  else if data.get! i == 13 && data.get! (i + 1) == 10 then some i
  else findCrlfAux data (i + 1)

private def findCrlf (data : ByteArray) (start : Nat) : Option Nat :=
  findCrlfAux data start

private def hexDigitVal (b : UInt8) : Option Nat :=
  let n := b.toNat
  if 48 <= n && n <= 57 then some (n - 48)
  else if 65 <= n && n <= 70 then some (n - 55)
  else if 97 <= n && n <= 102 then some (n - 87)
  else none

private def parseHexNat (data : ByteArray) (start stop : Nat) : Option Nat :=
  if start >= stop then none
  else
    let rec go (i : Nat) (acc : Nat) : Option Nat :=
      if i >= stop then some acc
      else
        match hexDigitVal (data.get! i) with
        | none => none
        | some d => go (i + 1) (acc * 16 + d)
    go start 0

private partial def decodeChunkedAux (data : ByteArray) (pos : Nat) (acc : ByteArray) :
    Option ByteArray :=
  match findCrlf data pos with
  | none => none
  | some lineEnd =>
      let sizeEnd :=
        match (List.range (lineEnd - pos)).find? (fun i => data.get! (pos + i) == 59) with
        | some i => pos + i
        | none => lineEnd
      match parseHexNat data pos sizeEnd with
      | none => none
      | some size =>
          if size == 0 then
            if lineEnd + 2 <= data.size then some acc else none
          else
            let chunkStart := lineEnd + 2
            let chunkEnd := chunkStart + size
            if chunkEnd + 2 > data.size then none
            else if data.get! chunkEnd != 13 || data.get! (chunkEnd + 1) != 10 then none
            else decodeChunkedAux data (chunkEnd + 2) (acc ++ data.extract chunkStart chunkEnd)

private def decodeChunked (data : ByteArray) : Option ByteArray :=
  decodeChunkedAux data 0 ByteArray.empty

private structure ResponseHead where
  status : Nat
  headers : List (String × String)

private def parseResponseHead (bytes : ByteArray) (headerEnd : Nat) :
    Except ExportError ResponseHead := do
  let headBytes := bytes.extract 0 (headerEnd - 4)
  let headText ←
    match String.fromUTF8? headBytes with
    | some s => pure s
    | none => throw (transportError "invalid HTTP response: header block is not valid UTF-8")
  match headText.splitOn "\r\n" with
  | [] => throw (transportError "invalid HTTP response: missing status line")
  | statusLine :: headerLines =>
      let parts := statusLine.splitOn " "
      match parts with
      | proto :: code :: _ =>
          if !proto.startsWith "HTTP/" then
            throw (transportError s!"invalid HTTP response: malformed status line '{statusLine}'")
          let status ←
            match parseDigits? code.toList with
            | some n => pure n
            | none => throw (transportError s!"invalid HTTP response: malformed status code '{code}'")
          let parsedHeaders := headerLines.filterMap fun line =>
            if line.isEmpty then none
            else
              match splitFirstChar ':' line.toList with
              | none => none
              | some (kChars, vChars) =>
                  let key := trimAscii (String.ofList kChars)
                  let value := trimAscii (String.ofList vChars)
                  if key.isEmpty then none else some (key, value)
          pure { status := status, headers := parsedHeaders }
      | _ => throw (transportError s!"invalid HTTP response: malformed status line '{statusLine}'")

private inductive AsyncFailure where
  | timeout
  | io (detail : String)
  deriving Repr

private def AsyncFailure.errorFor (url : String) (timeoutMs : Nat) : AsyncFailure → ExportError
  | .timeout => transportError s!"request timed out after {timeoutMs} ms for URL '{url}'" url
  | .io detail => transportError s!"transport failure for URL '{url}'" detail

private partial def pollTask {α : Type} (t : Task α) (deadline : Nat) : IO (Option α) := do
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    let now ← IO.monoNanosNow
    if now >= deadline then
      pure none
    else
      let remainingMs := (deadline - now + 999_999) / 1_000_000
      let chunk := min 5 (max 1 remainingMs)
      IO.sleep chunk.toUInt32
      pollTask t deadline

private def runAsyncDeadline {α : Type} (deadline : Option Nat) (act : Std.Async.Async α) :
    IO (Except AsyncFailure α) := do
  match deadline with
  | none =>
      try
        pure (Except.ok (← Std.Async.Async.block act))
      catch e =>
        pure (Except.error (AsyncFailure.io (toString e)))
  | some d =>
      let now ← IO.monoNanosNow
      if now >= d then
        pure (Except.error AsyncFailure.timeout)
      else
        let t ← IO.asTask (do
          try
            let value ← Std.Async.Async.block act
            pure (Except.ok value : Except AsyncFailure α)
          catch e =>
            pure (Except.error (AsyncFailure.io (toString e)) : Except AsyncFailure α))
        match ← pollTask t d with
        | none => pure (Except.error AsyncFailure.timeout)
        | some outer =>
            match outer with
            | Except.ok inner => pure inner
            | Except.error e => pure (Except.error (AsyncFailure.io (toString e)))

private def recvDeadline (client : Std.Async.TCP.Socket.Client) (deadline : Option Nat)
    (size : UInt64) : IO (Except AsyncFailure (Option ByteArray)) := do
  match deadline with
  | none =>
      try
        pure (.ok (← Std.Async.Async.block (Std.Async.TCP.Socket.Client.recv? client size)))
      catch e =>
        pure (.error (.io (toString e)))
  | some d =>
      let now ← IO.monoNanosNow
      if now >= d then
        pure (.error .timeout)
      else
        let remainingMs := (d - now + 999_999) / 1_000_000
        let sleepSel ← Std.Async.Async.block (Std.Async.Selector.sleep
          (Std.Time.Millisecond.Offset.ofNat (max 1 remainingMs)))
        let recvSelectable : Std.Async.Selectable (Except AsyncFailure (Option ByteArray)) := {
          β := Option ByteArray
          selector := Std.Async.TCP.Socket.Client.recvSelector client size
          cont := fun data => pure (Except.ok data)
        }
        let timerSelectable : Std.Async.Selectable (Except AsyncFailure (Option ByteArray)) := {
          β := Unit
          selector := sleepSel
          cont := fun _ => pure (Except.error AsyncFailure.timeout)
        }
        try
          pure (← Std.Async.Async.block (Std.Async.Selectable.one #[recvSelectable, timerSelectable]))
        catch e =>
          pure (.error (.io (toString e)))

private def bodyStringError (err : ExportError) : AsyncFailure :=
  .io (if err.details.isEmpty then err.message else s!"{err.message}: {err.details}")

private partial def readResponse (client : Std.Async.TCP.Socket.Client) (deadline : Option Nat)
    (buffer : ByteArray) : IO (Except AsyncFailure HttpResponse) := do
  let recvChunk : IO (Except AsyncFailure (Option ByteArray)) :=
    recvDeadline client deadline 4096
  match findHeaderEnd buffer with
  | none =>
      match ← recvChunk with
      | Except.error e => pure (Except.error e)
      | Except.ok none =>
          pure (Except.error (AsyncFailure.io
            "connection closed before HTTP response headers were complete"))
      | Except.ok (some chunk) =>
          readResponse client deadline (buffer ++ chunk)
  | some headerEnd =>
      match parseResponseHead buffer headerEnd with
      | Except.error e => pure (Except.error (bodyStringError e))
      | Except.ok head =>
          let initialBody := buffer.extract headerEnd buffer.size
          if hasChunkedEncoding head.headers then
            let rec readChunkedToClose (acc : ByteArray) :
                IO (Except AsyncFailure ByteArray) := do
              match ← recvChunk with
              | Except.error e => pure (Except.error e)
              | Except.ok none => pure (Except.ok acc)
              | Except.ok (some chunk) => readChunkedToClose (acc ++ chunk)
            match ← readChunkedToClose initialBody with
            | Except.error e => pure (Except.error e)
            | Except.ok rawBody =>
                match decodeChunked rawBody with
                | none => pure (Except.error (AsyncFailure.io
                    "invalid HTTP response: malformed chunked body"))
                | some bodyBytes =>
                    match String.fromUTF8? bodyBytes with
                    | none => pure (Except.error (AsyncFailure.io
                        "invalid HTTP response: body is not valid UTF-8"))
                    | some body =>
                        pure (Except.ok
                          { status := head.status, headers := head.headers, body := body })
          else
            match header? head.headers "content-length" with
            | some raw =>
                match parseDigits? (trimAscii raw).toList with
                | none => pure (Except.error (AsyncFailure.io
                    s!"invalid HTTP response: malformed Content-Length '{raw}'"))
                | some contentLength =>
                    let rec readLength (acc : ByteArray) :
                        IO (Except AsyncFailure (Except String ByteArray)) := do
                      if acc.size >= contentLength then
                        pure (Except.ok (Except.ok (acc.extract 0 contentLength)))
                      else
                        match ← recvChunk with
                        | Except.error e => pure (Except.error e)
                        | Except.ok none => pure (Except.error (AsyncFailure.io
                            "connection closed before HTTP response body was complete"))
                        | Except.ok (some chunk) => readLength (acc ++ chunk)
                    match ← readLength initialBody with
                    | Except.error e => pure (Except.error e)
                    | Except.ok (Except.error e) => pure (Except.error (AsyncFailure.io e))
                    | Except.ok (Except.ok bodyBytes) =>
                        match String.fromUTF8? bodyBytes with
                        | none => pure (Except.error (AsyncFailure.io
                            "invalid HTTP response: body is not valid UTF-8"))
                        | some body =>
                            pure (Except.ok
                              { status := head.status, headers := head.headers, body := body })
            | none =>
                let rec readPlainToClose (acc : ByteArray) :
                    IO (Except AsyncFailure ByteArray) := do
                  match ← recvChunk with
                  | Except.error e => pure (Except.error e)
                  | Except.ok none => pure (Except.ok acc)
                  | Except.ok (some chunk) => readPlainToClose (acc ++ chunk)
                match ← readPlainToClose initialBody with
                | Except.error e => pure (Except.error e)
                | Except.ok bodyBytes =>
                    match String.fromUTF8? bodyBytes with
                    | none => pure (Except.error (AsyncFailure.io
                        "invalid HTTP response: body is not valid UTF-8"))
                    | some body =>
                        pure (Except.ok
                          { status := head.status, headers := head.headers, body := body })

private def requestBytes (req : HttpRequest) (parsed : ParsedUrl) : ByteArray :=
  let bodyBytes := req.body.toUTF8
  let findHeader (name : String) : Option String :=
    let target := name.toLower
    (req.headers.find? (fun (k, _) => k.toLower == target)).map Prod.snd
  let contentType := (findHeader "Content-Type").getD "application/json"
  let hostValue := (findHeader "Host").getD parsed.hostHeader
  let otherHeaders := req.headers.filter fun (k, _) =>
    let l := k.toLower
    l != "content-type" && l != "host" && l != "content-length" && l != "connection"
  let lines : List (String × String) :=
    [ ("Host", hostValue)
    , ("Content-Type", contentType)
    , ("Content-Length", toString bodyBytes.size)
    , ("Connection", "close") ] ++ otherHeaders
  let head :=
    s!"{req.method} {parsed.path} HTTP/1.1\r\n" ++
    String.join (lines.map (fun (k, v) => s!"{k}: {v}\r\n")) ++ "\r\n"
  head.toUTF8 ++ bodyBytes

private def sendDefault (req : HttpRequest) : IO (Except ExportError HttpResponse) := do
  try
    match parseUrl req.url with
    | Except.error e => pure (Except.error e : Except ExportError HttpResponse)
    | Except.ok parsed =>
        let deadline : Option Nat ←
          if req.timeoutMs == 0 then pure none
          else do
            let now ← IO.monoNanosNow
            pure (some (now + req.timeoutMs * 1_000_000))
        let clientResult : Except ExportError Std.Async.TCP.Socket.Client ←
          try
            pure (Except.ok (← Std.Async.TCP.Socket.Client.mk))
          catch e =>
            pure (Except.error
              (transportError s!"connection failed for URL '{req.url}'" (toString e)))
        match clientResult with
        | Except.error e => pure (Except.error e : Except ExportError HttpResponse)
        | Except.ok client =>
            let address : Std.Net.SocketAddress :=
              Std.Net.SocketAddress.v4 { addr := parsed.addr, port := parsed.port }
            match ← runAsyncDeadline deadline
                (Std.Async.TCP.Socket.Client.connect client address) with
            | Except.error e =>
                pure (Except.error (e.errorFor req.url req.timeoutMs) : Except ExportError HttpResponse)
            | Except.ok () =>
                let bytes := requestBytes req parsed
                match ← runAsyncDeadline deadline
                    (Std.Async.TCP.Socket.Client.send client bytes) with
                | Except.error e =>
                    pure (Except.error (e.errorFor req.url req.timeoutMs)
                      : Except ExportError HttpResponse)
                | Except.ok () =>
                    match ← readResponse client deadline ByteArray.empty with
                    | Except.error e =>
                        pure (Except.error (e.errorFor req.url req.timeoutMs)
                          : Except ExportError HttpResponse)
                    | Except.ok response => pure (Except.ok response)
  catch e =>
    pure (Except.error
      (transportError s!"transport failure for URL '{req.url}'" (toString e)))

end Transport

/-- The default HTTP/1.1 transport over plain `http://` using `Std.Async.TCP`. -/
def defaultTransport : Transport :=
  { name := "http", send := Transport.sendDefault }

end Otel.Export.Transport

end
