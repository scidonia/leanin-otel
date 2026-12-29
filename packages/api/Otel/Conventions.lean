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
def messagingSystem : String := "messaging.system"
def messagingOperation : String := "messaging.operation"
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
