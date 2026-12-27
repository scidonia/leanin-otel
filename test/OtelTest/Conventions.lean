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
  (urlFull, "url.full"),
  (urlPath, "url.path"),
  (urlQuery, "url.query"),
  (urlScheme, "url.scheme"),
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
  (rpcSystem, "rpc.system"),
  (rpcService, "rpc.service"),
  (rpcMethod, "rpc.method"),
  (errorType, "error.type"),
  (exceptionType, "exception.type"),
  (exceptionMessage, "exception.message"),
  (exceptionStacktrace, "exception.stacktrace"),
  (codeFunction, "code.function"),
  (codeNamespace, "code.namespace"),
  (codeFilepath, "code.filepath"),
  (codeLineno, "code.lineno")
]

def checkConventions (h : Harness) : IO Unit := do
  checkEq h "S1 convention constant count is 47" conventionPairs.length 47
  for (actual, expected) in conventionPairs do
    checkEq h s!"S1 key spelling {expected}" actual expected
  let actuals := conventionPairs.map (fun p => p.1)
  checkEq h "S1 no duplicate convention keys" actuals.eraseDups.length actuals.length

end OtelTest
