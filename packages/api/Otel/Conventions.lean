module

public section

namespace Otel

namespace Conventions

def serviceName : String := "service.name"
def serviceVersion : String := "service.version"
def serviceNamespace : String := "service.namespace"
def serviceInstanceId : String := "service.instance.id"
def telemetrySdkName : String := "telemetry.sdk.name"
def telemetrySdkLanguage : String := "telemetry.sdk.language"
def telemetrySdkVersion : String := "telemetry.sdk.version"
def hostName : String := "host.name"
def hostArch : String := "host.arch"
def osType : String := "os.type"
def osDescription : String := "os.description"
def processPid : String := "process.pid"
def processOwner : String := "process.owner"
def processRuntimeName : String := "process.runtime.name"
def processRuntimeVersion : String := "process.runtime.version"
def httpRequestMethod : String := "http.request.method"
def httpRoute : String := "http.route"
def httpResponseStatusCode : String := "http.response.status_code"
def httpRequestResendCount : String := "http.request.resend_count"
def urlFull : String := "url.full"
def urlPath : String := "url.path"
def urlQuery : String := "url.query"
def urlScheme : String := "url.scheme"
def urlTemplate : String := "url.template"
def serverAddress : String := "server.address"
def serverPort : String := "server.port"
def clientAddress : String := "client.address"
def userAgentOriginal : String := "user_agent.original"
def httpRequestBodySize : String := "http.request.body.size"
def httpResponseBodySize : String := "http.response.body.size"
def networkProtocolName : String := "network.protocol.name"
def networkProtocolVersion : String := "network.protocol.version"
def dbSystemName : String := "db.system.name"
def dbOperationName : String := "db.operation.name"
def dbCollectionName : String := "db.collection.name"
def dbNamespace : String := "db.namespace"
/-- `messaging.system` — deprecated messaging attribute key; new code uses
`messagingSystemName` (`messaging.system.name`) from the current OpenTelemetry messaging
semantic conventions. -/
def messagingSystem : String := "messaging.system"

/-- `messaging.operation` — deprecated messaging attribute key; the current conventions split
it into `messagingOperationType` (`messaging.operation.type`, one of the bounded operation
type values) and `messagingOperationName` (`messaging.operation.name`, a bounded
system-specific operation name). -/
def messagingOperation : String := "messaging.operation"

/-- `messaging.system.name` — the messaging system on the span (e.g. a broker product name). -/
def messagingSystemName : String := "messaging.system.name"

/-- `messaging.operation.type` — bounded operation type; use one of the
`messagingOperationType*` value constants. -/
def messagingOperationType : String := "messaging.operation.type"

/-- `messaging.operation.name` — bounded system-specific operation name; use one of the
`messagingOperationName*` value constants. -/
def messagingOperationName : String := "messaging.operation.name"

/-- `messaging.destination.name` — destination name; only for low-cardinality configured
literals, prefer `messagingDestinationTemplate` for patterned or variable subjects. -/
def messagingDestinationName : String := "messaging.destination.name"

/-- `messaging.destination.template` — destination template; preferred for patterned or
variable subjects (e.g. `orders.*`). -/
def messagingDestinationTemplate : String := "messaging.destination.template"

/-- `messaging.destination.subscription.name` — destination subscription name, for named
subscriptions. -/
def messagingDestinationSubscriptionName : String := "messaging.destination.subscription.name"

/-- `messaging.consumer.group.name` — consumer group name, for queue groups. -/
def messagingConsumerGroupName : String := "messaging.consumer.group.name"

/-- `messaging.message.id` — message identifier; record on per-message spans only. -/
def messagingMessageId : String := "messaging.message.id"

/-- `messaging.message.body.size` — message body size in bytes. -/
def messagingMessageBodySize : String := "messaging.message.body.size"

/-- `messaging.message.conversation_id` — message conversation identifier; record on
per-message spans only. -/
def messagingMessageConversationId : String := "messaging.message.conversation_id"

/-- `messaging.batch.message_count` — number of messages in a batch; record on batch
operations. -/
def messagingBatchMessageCount : String := "messaging.batch.message_count"

/-- Bounded `messaging.operation.type` value: `create`. -/
def messagingOperationTypeCreate : String := "create"

/-- Bounded `messaging.operation.type` value: `send`. -/
def messagingOperationTypeSend : String := "send"

/-- Bounded `messaging.operation.type` value: `receive`. -/
def messagingOperationTypeReceive : String := "receive"

/-- Bounded `messaging.operation.type` value: `process`. -/
def messagingOperationTypeProcess : String := "process"

/-- Bounded `messaging.operation.type` value: `settle`. -/
def messagingOperationTypeSettle : String := "settle"

/-- Bounded `messaging.operation.name` value: `publish`. -/
def messagingOperationNamePublish : String := "publish"

/-- Bounded `messaging.operation.name` value: `ack`. -/
def messagingOperationNameAck : String := "ack"

/-- Bounded `messaging.operation.name` value: `nack`. -/
def messagingOperationNameNack : String := "nack"

/-- Bounded `messaging.operation.name` value: `term`. -/
def messagingOperationNameTerm : String := "term"

/-- Bounded `messaging.operation.name` value: `fetch`. -/
def messagingOperationNameFetch : String := "fetch"

/-- Bounded `messaging.operation.name` value: `request`. -/
def messagingOperationNameRequest : String := "request"

/-- Bounded `messaging.operation.name` value: `reply`. -/
def messagingOperationNameReply : String := "reply"

def rpcSystem : String := "rpc.system"
def rpcService : String := "rpc.service"
def rpcMethod : String := "rpc.method"
def errorType : String := "error.type"
def httpParseError : String := "http.parse_error"
def exceptionType : String := "exception.type"
def exceptionMessage : String := "exception.message"
def exceptionStacktrace : String := "exception.stacktrace"
def codeFunction : String := "code.function"
def codeNamespace : String := "code.namespace"
def codeFilepath : String := "code.filepath"
def codeLineno : String := "code.lineno"

end Conventions

end Otel
