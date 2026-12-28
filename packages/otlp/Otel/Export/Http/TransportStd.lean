
import Otel.Export.Http.Types
import TransportStd
import Http.Value
import Http.Wire.Types
import Http.Engine
import Tls.Config
import Std.Time

/-!
The default `Transport` backed by the released `sc-http-lean` v0.34.3 `transport-std` adapter.

Each call parses the request URL, method and headers into the shared `Http` values, carries the
request body as its UTF-8 bytes, and drives one `TransportStd.exchange` exchange over
`Std.Async`, collecting the response head and body chunks from `TransportStd.nextEvent`. A
one-shot exchange is used for every request over plain `http://` or `https://`, with HTTP/1.1
selected and no ALPN offer. HTTPS exchanges verify the server hostname and peer certificate
against the platform trust store plus the optional PEM CA file from `tlsCaFile`. A positive
`timeoutMs` maps to the exchange deadline (`0` disables the deadline).

Every adapter failure is returned as a structured `ExportError` with `operation = "transport"` and
`status = none`. The message names the failure class and the details carry the adapter error
class and its detail; an expired deadline maps to a message naming `timed out`.
-/


namespace Otel.Export.Http

private def transportError (message details : String := "") : ExportError :=
  { operation := "transport", message := message, details := details, status := none }

private def mapError (url : String) (timeoutMs : Nat) :
    _root_.TransportStd.Error → ExportError
  | .unsupportedScheme scheme =>
      transportError
        s!"unsupported scheme '{scheme}' in URL '{url}'; the transport supports http and https"
        s!"TransportStd.Error.unsupportedScheme: {scheme}"
  | .invalidUrl detail =>
      transportError s!"malformed URL '{url}': {detail}"
        s!"TransportStd.Error.invalidUrl: {detail}"
  | .resolveFailed detail =>
      transportError s!"name resolution failed for URL '{url}': {detail}"
        s!"TransportStd.Error.resolveFailed: {detail}"
  | .connectFailed detail =>
      transportError s!"connection failed for URL '{url}': {detail}"
        s!"TransportStd.Error.connectFailed: {detail}"
  | .sendFailed detail =>
      transportError s!"send failed for URL '{url}': {detail}"
        s!"TransportStd.Error.sendFailed: {detail}"
  | .receiveFailed detail =>
      transportError s!"receive failed for URL '{url}': {detail}"
        s!"TransportStd.Error.receiveFailed: {detail}"
  | .tls error =>
      transportError s!"TLS failure for URL '{url}': {reprStr error}"
        s!"TransportStd.Error.tls: {reprStr error}"
  | .alpnMismatch protocol =>
      transportError
        s!"ALPN mismatch for URL '{url}': peer selected '{protocol}', expected http/1.1"
        s!"TransportStd.Error.alpnMismatch: {protocol}"
  | .deadlineExpired =>
      if timeoutMs > 0 then
        transportError s!"request timed out after {timeoutMs} ms for URL '{url}'"
          "TransportStd.Error.deadlineExpired"
      else
        transportError s!"request deadline expired for URL '{url}'"
          "TransportStd.Error.deadlineExpired"
  | .cancelled =>
      transportError s!"request cancelled for URL '{url}'"
        "TransportStd.Error.cancelled"
  | .protocolFailed failure =>
      transportError
        s!"protocol failure on the connection for URL '{url}': {reprStr failure}"
        s!"TransportStd.Error.protocolFailed: {reprStr failure}"
  | .h2 error =>
      transportError s!"HTTP/2 exchange failure for URL '{url}': {reprStr error}"
        s!"TransportStd.Error.h2: {reprStr error}"

private def prepareRequest (req : HttpRequest) :
    Except ExportError _root_.Http.Request := do
  let url ←
    match _root_.Http.Url.parse? req.url with
    | some url => pure url
    | none => throw (transportError s!"malformed URL '{req.url}'" "http URL parser refused it")
  let method ←
    match _root_.Http.Method.ofString? req.method with
    | some method => pure method
    | none =>
        throw (transportError s!"invalid HTTP method '{req.method}'"
          "method is not an HTTP token")
  let mut headers : Array _root_.Http.Header := #[]
  for (name, value) in req.headers do
    match _root_.Http.Header.ofText? name value with
    | .ok header => headers := headers.push header
    | .error error =>
        throw (transportError s!"malformed header '{name}' in request" (reprStr error))
  pure { method := method, url := url, headers := headers, body := req.body.toUTF8 }

private partial def collectEvents (req : HttpRequest)
    (exchange : _root_.TransportStd.Exchange) :
    IO (Except ExportError HttpResponse) := do
  let mut status? : Option Nat := none
  let mut headers : List (String × String) := []
  let mut body : ByteArray := ByteArray.empty
  let mut failure? : Option ExportError := none
  let mut done := false
  while !done do
    match ← _root_.TransportStd.nextEvent exchange with
    | .error error =>
        failure? := some (mapError req.url req.timeoutMs error)
        done := true
    | .ok none =>
        failure? := some (transportError
          s!"response stream ended before completion for URL '{req.url}'"
          "TransportStd.Event stream ended before complete")
        done := true
    | .ok (some .complete) => done := true
    | .ok (some (.head head)) =>
        status? := some head.status.code
        headers := head.headers.toList.map fun header =>
          (header.name, _root_.Http.Header.textValue? header |>.getD header.value)
    | .ok (some (.body chunk)) =>
        body := body ++ chunk
    | .ok (some (.trailers _)) => pure ()
  let _ ← _root_.TransportStd.Exchange.close exchange
  match failure? with
  | some error => pure (.error error)
  | none =>
      match status? with
      | none =>
          pure (.error (transportError
            s!"invalid HTTP response from '{req.url}': missing response head"
            "TransportStd.Event stream carried no head"))
      | some status =>
          match String.fromUTF8? body with
          | some text =>
              pure (.ok { status := status, headers := headers, body := text })
          | none =>
              pure (.error (transportError
                s!"invalid HTTP response body from '{req.url}': body is not valid UTF-8"
                "the response body is not valid UTF-8"))

private def sendDefault (req : HttpRequest) : IO (Except ExportError HttpResponse) := do
  try
    match prepareRequest req with
    | .error error => pure (.error error)
    | .ok httpRequest =>
        let timeoutMs := req.timeoutMs
        let config : _root_.TransportStd.Config := {
          deadline :=
            if timeoutMs == 0 then none
            else some (Std.Time.Millisecond.Offset.ofNat timeoutMs)
          connectTimeout := none
          tlsCaFile := req.tlsCaFile
          tlsServerName := none
          tlsAlpn := #[]
          protocol := .http1 }
        match ← _root_.TransportStd.exchange config httpRequest with
        | .error error => pure (.error (mapError req.url timeoutMs error))
        | .ok exchange => collectEvents req exchange
  catch error =>
    pure (.error (transportError s!"transport failure for URL '{req.url}'"
      (toString error)))

/-- The default transport backed by the `sc-http-lean` `TransportStd` adapter. -/
def defaultTransport : Transport :=
  { name := "http", send := sendDefault }

end Otel.Export.Http

