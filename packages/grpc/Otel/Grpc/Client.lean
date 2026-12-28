
import Otel.Export
import Otel.Grpc.Config
import Grpc
import GrpcLeanin.Error
import GrpcLeanin.Channel
import GrpcLeanin.Call
import GrpcLeanin.Unary
import TransportLeanin.Client
import TransportLeanin.Config
import Http.Client.Config
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Clock
import LeanIn.Task.Basic
import LeanIn.Task.Error
import LeanIn.Sched.Executor
import Std.Sync

/-!
The opaque OTLP/gRPC client shared by the three signal exporters.

`Client.new` validates the shared transport requested by the resolved configuration, starts one
LeanIn executor with one carrier task, creates one hooks/clock/controls set and one
`GrpcLeanin.Channel` inside that carrier program, and runs a serialized request loop. Export calls
arrive through a mutex/condvar inbox with a per-request `IO.Promise`; each unary call runs on
worker lane 0 through `LeanIn.Runtime.Pinned.startOn` and `PinnedEntry.await`. The same channel is
reused across every batch and signal until `Client.close` sends a stop request, closes the
channel, and waits for the carrier task to complete. `Client.close` is idempotent; an export
submitted after close is refused immediately without touching the channel.
-/


namespace Otel.Grpc

open GrpcLeanin

private def configureError (subject reason : String) : ExportError :=
  { operation := "configure"
    message := s!"otlp/grpc {subject} refused: {reason}"
    details := ""
    status := none }

private def exportClosedError (signalName : String) : ExportError :=
  { operation := "export"
    message := s!"otlp/grpc {signalName} export failed: client closed"
    details := "client closed"
    status := none }

private def exportExceptionError (signalName detail : String) : ExportError :=
  { operation := "export"
    message := s!"otlp/grpc {signalName} export failed: exception: {detail}"
    details := detail
    status := none }

private def statusCodeName : Grpc.StatusCode → String
  | .ok => "ok"
  | .cancelled => "cancelled"
  | .unknown => "unknown"
  | .invalidArgument => "invalidArgument"
  | .deadlineExceeded => "deadlineExceeded"
  | .notFound => "notFound"
  | .alreadyExists => "alreadyExists"
  | .permissionDenied => "permissionDenied"
  | .resourceExhausted => "resourceExhausted"
  | .failedPrecondition => "failedPrecondition"
  | .aborted => "aborted"
  | .outOfRange => "outOfRange"
  | .unimplemented => "unimplemented"
  | .internal => "internal"
  | .unavailable => "unavailable"
  | .dataLoss => "dataLoss"
  | .unauthenticated => "unauthenticated"
  | .unrecognized _ => "unrecognized"

private def mapGrpcError (signalName : String) : GrpcLeanin.Error → ExportError
  | .status status _ _ _ _ =>
      { operation := "export"
        status := some status.code.number.toNat
        message :=
          s!"otlp/grpc {signalName} export failed: gRPC status \
            {statusCodeName status.code} ({status.code.number}): {status.message}"
        details := status.message }
  | error@(.ownerLane _) =>
      let detail := GrpcLeanin.Error.message error
      { operation := "export"
        status := some (GrpcLeanin.Error.code error).number.toNat
        message :=
          s!"otlp/grpc {signalName} export failed: owner lane refused: {detail}"
        details := detail }
  | error@(.protocol detail) =>
      { operation := "export"
        status := some (GrpcLeanin.Error.code error).number.toNat
        message := s!"otlp/grpc {signalName} export failed: protocol error: {detail}"
        details := detail }

private def mapCloseError (error : GrpcLeanin.Error) : ExportError :=
  let code := GrpcLeanin.Error.code error
  let detail := GrpcLeanin.Error.message error
  { operation := "close"
    status := some code.number.toNat
    message :=
      s!"otlp/grpc close failed: gRPC status {statusCodeName code} ({code.number}): {detail}"
    details := detail }

private def closeExceptionError (detail : String) : ExportError :=
  { operation := "close"
    status := none
    message := s!"otlp/grpc close failed: {detail}"
    details := detail }

/-- Convert package TLS settings into `Http.Client.TlsConfig`, or report why they are invalid. -/
def Internal.validateTlsConfig (tls : TlsSettings) :
    Except String Http.Client.TlsConfig := do
  match tls.clientCertificate, tls.clientKey with
  | some _, none => throw "client certificate requires a client key"
  | none, some _ => throw "client key requires a client certificate"
  | _, _ => pure ()
  match tls.serverName with
  | some name =>
      if !Http.Client.TlsConfig.validServerName name then
        throw s!"invalid TLS server name '{name}'"
  | none => pure ()
  let clientIdentity :=
    match tls.clientCertificate, tls.clientKey with
    | some cert, some key => some { certFile := cert, keyFile := key }
    | _, _ => none
  pure {
    verification := { caFile := tls.certificate }
    clientIdentity := clientIdentity
    serverName := tls.serverName }

private structure SharedTransport where
  endpoint : Endpoint
  tlsConfig : Http.Client.TlsConfig

private def resolveSharedTransport (config : Config) :
    Except ExportError SharedTransport := do
  let enabled : List (String × SignalConfig) :=
    [("traces", config.traces), ("logs", config.logs), ("metrics", config.metrics)]
      |>.filter (fun (_, signal) => signal.enabled)
  match enabled with
  | [] =>
      throw (configureError "client" "no enabled OTLP/gRPC signal")
  | (_, first) :: rest =>
      let endpoint ←
        match first.endpoint with
        | some endpoint => pure endpoint
        | none => throw (configureError "client" "missing endpoint")
      for (_, signal) in rest do
        match signal.endpoint with
        | none => throw (configureError "client" "missing endpoint")
        | some other =>
            if other != endpoint then
              throw (configureError "client" "endpoint mismatch across enabled signals")
      if endpoint.security == .tls then
        let tlsConfig ←
          match Internal.validateTlsConfig first.tls with
          | .ok tlsConfig => pure tlsConfig
          | .error detail =>
              throw (configureError "client" s!"invalid TLS configuration: {detail}")
        for (_, signal) in rest do
          if signal.tls != first.tls then
            throw (configureError "client" "endpoint mismatch across enabled signals")
        pure { endpoint := endpoint, tlsConfig := tlsConfig }
      else
        pure { endpoint := endpoint, tlsConfig := {} }

/-! ## Inbox and request loop -/

private structure ExportRequest where
  signalName : String
  path : String
  payload : ByteArray
  metadata : List Grpc.MetaEntry
  timeoutMs : Nat
  promise : IO.Promise (Except ExportError Unit)

private inductive InboxItem where
  | export (request : ExportRequest)
  | stop

private structure InboxState where
  items : Std.Queue InboxItem := Std.Queue.empty
  closed : Bool := false

private structure Inbox where
  state : Std.Mutex InboxState
  cv : Std.Condvar

private def Inbox.new : IO Inbox := do
  pure { state := ← Std.Mutex.new ({} : InboxState), cv := ← Std.Condvar.new }

private def Inbox.submit (inbox : Inbox) (request : ExportRequest) : IO Bool := do
  let accepted ← inbox.state.atomically do
    let state ← get
    if state.closed then
      pure false
    else
      set { state with items := state.items.enqueue (.export request) }
      pure true
  if accepted then
    inbox.cv.notifyAll
  pure accepted

private def Inbox.requestClose (inbox : Inbox) : IO Unit := do
  let notify ← inbox.state.atomically do
    let state ← get
    if state.closed then
      pure false
    else
      set { state with
        closed := true
        items := state.items.enqueue .stop }
      pure true
  if notify then
    inbox.cv.notifyAll

private partial def Inbox.take (inbox : Inbox) : IO InboxItem := do
  let step ← inbox.state.atomically do
    let state ← get
    match state.items.dequeue? with
    | some (item, rest) =>
        set { state with items := rest }
        pure (some item)
    | none =>
        inbox.cv.wait inbox.state.mutex
        pure none
  match step with
  | some item => pure item
  | none => Inbox.take inbox

private def guardIO {α : Type} (action : IO α) : LeanIn.Task.EAsync IO.Error α :=
  ⟨fun k ctx => do
    try
      let value ← action
      k (.ok value) ctx
    catch error =>
      k (.error error) ctx⟩

private def pinnedAction {α : Type} (action : LeanIn.Task.Async α) :
    LeanIn.Runtime.Pinned α :=
  LeanIn.Runtime.Pinned.awaitShared
    (LeanIn.Runtime.Shared.ofEAsync (LeanIn.Task.EAsync.ofAsync action))

private def callOnWorker {cap : Nat} {α : Type} (e : LeanIn.Runtime.Executor cap)
    (worker : Nat) (action : LeanIn.Task.Async α) :
    LeanIn.Task.Async (Except String α) := do
  match ← LeanIn.Runtime.Pinned.startOn e worker (pinnedAction action) with
  | .error refusal =>
      pure (.error s!"Pinned.startOn {worker} refused: {reprStr refusal}")
  | .ok entry =>
      match ← LeanIn.Runtime.PinnedEntry.await entry with
      | .completed value => pure (.ok value)
      | .failed cause => pure (.error s!"the pinned entry failed: {cause}")
      | .cancelled cause => pure (.error s!"the pinned entry was cancelled: {cause}")
      | .laneStopped => pure (.error "the pinned entry settled laneStopped")

private partial def processRequest {cap : Nat} (e : LeanIn.Runtime.Executor cap)
    (channel : GrpcLeanin.Channel) (request : ExportRequest) :
    LeanIn.Task.EAsync IO.Error Unit := do
  let options : CallOptions := {
    metadata := request.metadata
    timeout? :=
      if request.timeoutMs == 0 then none
      else some { nanoseconds := request.timeoutMs * 1_000_000 } }
  let outcome ← LeanIn.Task.EAsync.ofAsync
    (callOnWorker e 0
      (GrpcLeanin.unary channel request.path request.payload options))
  let result : Except ExportError Unit :=
    match outcome with
    | .error detail => .error (exportExceptionError request.signalName detail)
    | .ok (Except.error error) => .error (mapGrpcError request.signalName error)
    | .ok (Except.ok _response) => .ok ()
  let _ ← guardIO (request.promise.resolve result)
  pure ()

private partial def requestLoop {cap : Nat} (e : LeanIn.Runtime.Executor cap)
    (channel : GrpcLeanin.Channel) (inbox : Inbox) :
    LeanIn.Task.EAsync IO.Error GrpcLeanin.Channel := do
  let item ← guardIO (Inbox.take inbox)
  match item with
  | .stop => pure channel
  | .export request =>
      processRequest e channel request
      requestLoop e channel inbox

private def resolveReadyOnce (state : Std.Mutex Bool)
    (promise : IO.Promise (Except ExportError Unit))
    (value : Except ExportError Unit) : IO Unit := do
  let first ← state.atomically do
    let done ← get
    if done then
      pure false
    else
      set true
      pure true
  if first then
    promise.resolve value

private def serviceLoop {cap : Nat} (e : LeanIn.Runtime.Executor cap)
    (endpoint : Endpoint) (tlsConfig : Http.Client.TlsConfig) (inbox : Inbox)
    (ready : IO.Promise (Except ExportError Unit)) (readyState : Std.Mutex Bool) :
    LeanIn.Task.EAsync IO.Error (Option GrpcLeanin.Channel) := do
  let hooks ← guardIO LeanIn.Runtime.Hooks.new
  let clock := LeanIn.Runtime.Clock.live hooks
  let controls ← guardIO (TransportLeanin.Controls.withoutStop hooks clock)
  let channelConfig : GrpcLeanin.ChannelConfig := {
    authority := endpoint.authority
    security :=
      match endpoint.security with
      | .cleartext => .cleartext
      | .tls => .tls
    tls := tlsConfig }
  let outcome ← LeanIn.Task.EAsync.ofAsync
    (callOnWorker e 0
      (LeanIn.Task.Async.ofIO
        (GrpcLeanin.Channel.new e channelConfig clock (pure controls))))
  match outcome with
  | .error detail =>
      let error := configureError "client" detail
      let _ ← guardIO (resolveReadyOnce readyState ready (.error error))
      pure none
  | .ok (Except.error error) =>
      let refusal := configureError "client" (GrpcLeanin.Error.message error)
      let _ ← guardIO (resolveReadyOnce readyState ready (.error refusal))
      pure none
  | .ok (Except.ok channel) =>
      let _ ← guardIO (resolveReadyOnce readyState ready (.ok ()))
      let closed ← requestLoop e channel inbox
      pure (some closed)

/-! ## Opaque client handle -/

private structure ClientImpl where
  inbox : Inbox
  endpoint : Endpoint
  done : IO.Promise (Option ExportError)

private structure ClientSpec where
  ty : Type
  ofImpl : ClientImpl → ty
  toImpl : ty → ClientImpl

private def clientSpecImpl : ClientSpec where
  ty := ClientImpl
  ofImpl := id
  toImpl := id

private opaque clientSpec : ClientSpec := clientSpecImpl

/-- An opaque OTLP/gRPC client owning one reused channel and its carrier service loop. -/
def Client : Type := clientSpec.ty

private def mkClient (impl : ClientImpl) : Client := clientSpec.ofImpl impl

private def clientImpl (client : Client) : ClientImpl := clientSpec.toImpl client

namespace Client

/-- Read-only shared channel authority, `host[:port]`. -/
def authority (client : Client) : String := (clientImpl client).endpoint.authority

/-- Read-only shared channel transport security. -/
def security (client : Client) : Security := (clientImpl client).endpoint.security

/-- Create a client and its single reused channel, or refuse configuration with a structured error. -/
def new (config : Config) : IO (Except ExportError Client) := do
  match resolveSharedTransport config with
  | .error error => pure (.error error)
  | .ok transport =>
      let inbox ← Inbox.new
      let readyState ← Std.Mutex.new false
      let ready ← IO.Promise.new (α := Except ExportError Unit)
      let done ← IO.Promise.new (α := Option ExportError)
      let _thread ← IO.asTask (do
        let outcome ←
          try
            let e ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
            let (_, result) ← LeanIn.Runtime.runCarriers e 1
              (serviceLoop e transport.endpoint transport.tlsConfig inbox ready readyState)
            match result with
            | .ok none => pure none
            | .ok (some channel) =>
                match ← GrpcLeanin.Channel.close channel with
                | none => pure none
                | some error => pure (some (mapCloseError error))
            | .error error =>
                let detail := toString error
                let refusal := configureError "client" detail
                let _ ← resolveReadyOnce readyState ready (.error refusal)
                pure (some (closeExceptionError detail))
          catch error =>
            let detail := toString error
            let refusal := configureError "client" detail
            let _ ← resolveReadyOnce readyState ready (.error refusal)
            pure (some (closeExceptionError detail))
        done.resolve outcome) _root_.Task.Priority.dedicated
      let readyResult ←
        match ← IO.wait ready.result? with
        | some result => pure result
        | none => pure (.error (configureError "client" "readiness unresolved"))
      match readyResult with
      | .error error =>
          let _ ← IO.wait done.result?
          pure (.error error)
      | .ok () =>
          pure (.ok (mkClient { inbox := inbox, endpoint := transport.endpoint, done := done }))

/-- Close the client's channel and stop its carrier task; idempotent. -/
def close (client : Client) : IO (Option ExportError) := do
  let impl := clientImpl client
  impl.inbox.requestClose
  match ← IO.wait impl.done.result? with
  | some result => pure result
  | none => pure (some (closeExceptionError "close promise resolved without a result"))

/-- Send one encoded OTLP/gRPC unary call on the shared channel (internal to the exporters). -/
def unary (client : Client) (signalName path : String) (payload : ByteArray)
    (metadata : List Grpc.MetaEntry) (timeoutMs : Nat) :
    IO (Except ExportError Unit) := do
  let impl := clientImpl client
  try
    let promise ← IO.Promise.new (α := Except ExportError Unit)
    let request : ExportRequest := {
      signalName := signalName
      path := path
      payload := payload
      metadata := metadata
      timeoutMs := timeoutMs
      promise := promise }
    let accepted ← impl.inbox.submit request
    if !accepted then
      pure (.error (exportClosedError signalName))
    else
      match ← IO.wait promise.result? with
      | some result => pure result
      | none => pure (.error (exportExceptionError signalName "export promise unresolved"))
  catch error =>
    pure (.error (exportExceptionError signalName (toString error)))

end Client

end Otel.Grpc

