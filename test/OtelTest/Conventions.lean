import OtelTest.Foundation
import Otel.Conventions

namespace OtelTest

open Otel.Conventions

private def conventionPairs : List (String × String) := [
  (serviceName, "service.name"),
  (serviceVersion, "service.version"),
  (serviceNamespace, "service.namespace"),
  (serviceInstanceId, "service.instance.id"),
  (telemetrySdkName, "telemetry.sdk.name"),
  (telemetrySdkLanguage, "telemetry.sdk.language"),
  (telemetrySdkVersion, "telemetry.sdk.version"),
  (hostName, "host.name"),
  (hostArch, "host.arch"),
  (osType, "os.type"),
  (osDescription, "os.description"),
  (processPid, "process.pid"),
  (processOwner, "process.owner"),
  (processRuntimeName, "process.runtime.name"),
  (processRuntimeVersion, "process.runtime.version"),
  (httpRequestMethod, "http.request.method"),
  (httpRoute, "http.route"),
  (httpResponseStatusCode, "http.response.status_code"),
  (httpRequestResendCount, "http.request.resend_count"),
  (urlFull, "url.full"),
  (urlPath, "url.path"),
  (urlQuery, "url.query"),
  (urlScheme, "url.scheme"),
  (urlTemplate, "url.template"),
  (serverAddress, "server.address"),
  (serverPort, "server.port"),
  (clientAddress, "client.address"),
  (userAgentOriginal, "user_agent.original"),
  (httpRequestBodySize, "http.request.body.size"),
  (httpResponseBodySize, "http.response.body.size"),
  (networkProtocolName, "network.protocol.name"),
  (networkProtocolVersion, "network.protocol.version"),
  (dbSystemName, "db.system.name"),
  (dbOperationName, "db.operation.name"),
  (dbCollectionName, "db.collection.name"),
  (dbNamespace, "db.namespace"),
  (messagingSystem, "messaging.system"),
  (messagingOperation, "messaging.operation"),
  (messagingSystemName, "messaging.system.name"),
  (messagingOperationType, "messaging.operation.type"),
  (messagingOperationName, "messaging.operation.name"),
  (messagingDestinationName, "messaging.destination.name"),
  (messagingDestinationTemplate, "messaging.destination.template"),
  (messagingDestinationSubscriptionName, "messaging.destination.subscription.name"),
  (messagingConsumerGroupName, "messaging.consumer.group.name"),
  (messagingMessageId, "messaging.message.id"),
  (messagingMessageBodySize, "messaging.message.body.size"),
  (messagingMessageConversationId, "messaging.message.conversation_id"),
  (messagingBatchMessageCount, "messaging.batch.message_count"),
  (messagingOperationTypeCreate, "create"),
  (messagingOperationTypeSend, "send"),
  (messagingOperationTypeReceive, "receive"),
  (messagingOperationTypeProcess, "process"),
  (messagingOperationTypeSettle, "settle"),
  (messagingOperationNamePublish, "publish"),
  (messagingOperationNameAck, "ack"),
  (messagingOperationNameNack, "nack"),
  (messagingOperationNameTerm, "term"),
  (messagingOperationNameFetch, "fetch"),
  (messagingOperationNameRequest, "request"),
  (messagingOperationNameReply, "reply"),
  (rpcSystem, "rpc.system"),
  (rpcService, "rpc.service"),
  (rpcMethod, "rpc.method"),
  (errorType, "error.type"),
  (httpParseError, "http.parse_error"),
  (exceptionType, "exception.type"),
  (exceptionMessage, "exception.message"),
  (exceptionStacktrace, "exception.stacktrace"),
  (codeFunction, "code.function"),
  (codeNamespace, "code.namespace"),
  (codeFilepath, "code.filepath"),
  (codeLineno, "code.lineno")
]

def checkConventions (h : Harness) : IO Unit := do
  checkEq h "Convention constant count is 73" conventionPairs.length 73
  for (actual, expected) in conventionPairs do
    checkEq h s!"Convention key spelling {expected}" actual expected
  checkEq h "httpParseError value spelling" httpParseError "http.parse_error"
  let actuals := conventionPairs.map (fun p => p.1)
  checkEq h "No duplicate convention keys" actuals.eraseDups.length actuals.length
  let values := conventionPairs.map (fun p => p.2)
  checkEq h "No duplicate convention values" values.eraseDups.length values.length

end OtelTest
