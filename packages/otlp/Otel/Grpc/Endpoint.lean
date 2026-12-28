import Otel.Config
import Http.Value
import Http.Client.Config

/-!
Transport-specific endpoint and TLS validation for OTLP/gRPC over the shared `Otel.Config`.

The shared `Otel.Config` is the only environment parser. This module validates the resolved
endpoint string and TLS field values for the gRPC transport without parsing environment
variables; callers turn validation errors into structured configure refusals.
-/


namespace Otel.Grpc

/-- Transport security selected by an endpoint scheme. -/
inductive Security where
  | cleartext
  | tls
deriving Repr, BEq, DecidableEq, Inhabited

/-- A validated OTLP/gRPC endpoint: host, effective port (default `4317`), and security. -/
structure Endpoint where
  host : String
  port : Nat := 4317
  security : Security := .cleartext
deriving Repr, BEq, Inhabited

namespace Endpoint

/-- The endpoint's wire scheme (`http` for cleartext h2c, `https` for TLS). -/
def scheme (endpoint : Endpoint) : String :=
  if endpoint.security == .tls then "https" else "http"

/-- The channel authority `host[:port]` (IPv6 hosts bracketed). -/
def authority (endpoint : Endpoint) : String :=
  let host :=
    if endpoint.host.toList.any (fun c => c == ':') then "[" ++ endpoint.host ++ "]"
    else endpoint.host
  s!"{host}:{endpoint.port}"

private def hasChar (s : String) (c : Char) : Bool :=
  s.toList.any (fun x => x == c)

private def endpointPath (rest : String) : String :=
  match rest.splitOn "/" with
  | [] => ""
  | _ :: parts => "/" ++ String.intercalate "/" parts

private def endpointAuthority (rest : String) : String :=
  match rest.splitOn "/" with
  | [] => rest
  | part :: _ => part

/-- Validate an endpoint URL into its host, port, and transport security. -/
def parse (raw : String) : Except String Endpoint := do
  if hasChar raw '?' then throw "query is not allowed"
  if hasChar raw '#' then throw "fragment is not allowed"
  let (scheme, rest) ←
    match raw.splitOn "://" with
    | s :: r =>
        if s.isEmpty then throw "missing scheme (expected http:// or https://)"
        else pure (s.toLower, String.intercalate "://" r)
    | [] => throw "missing scheme (expected http:// or https://)"
  if scheme != "http" && scheme != "https" then
    throw s!"unsupported scheme '{scheme}' (expected http or https)"
  let authority := endpointAuthority rest
  let path := endpointPath rest
  if authority.isEmpty then throw "host is empty"
  if hasChar authority '@' then throw "userinfo is not allowed"
  if path != "" && path != "/" then throw s!"path '{path}' is not allowed"
  match Http.Url.parse? raw with
  | none => throw "invalid URL"
  | some url =>
      if url.host.isEmpty then throw "host is empty"
      let port := url.port.getD 4317
      let security : Security := if scheme == "https" then .tls else .cleartext
      pure { host := url.host.toLower, port := port, security := security }

end Endpoint

/-- Convert shared signal TLS settings into `Http.Client.TlsConfig`, or report why they are
invalid. -/
def validateTlsConfig (certificate clientCertificate clientKey serverName : Option String) :
    Except String Http.Client.TlsConfig := do
  match clientCertificate, clientKey with
  | some _, none => throw "client certificate requires a client key"
  | none, some _ => throw "client key requires a client certificate"
  | _, _ => pure ()
  match serverName with
  | some name =>
      if !Http.Client.TlsConfig.validServerName name then
        throw s!"invalid TLS server name '{name}'"
  | none => pure ()
  let clientIdentity :=
    match clientCertificate, clientKey with
    | some cert, some key => some { certFile := cert, keyFile := key }
    | _, _ => none
  pure {
    verification := { caFile := certificate }
    clientIdentity := clientIdentity
    serverName := serverName }

end Otel.Grpc
