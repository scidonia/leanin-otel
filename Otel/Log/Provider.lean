module

public import Otel.Log
public import Otel.Data
public import Otel.Clock

/-!
Logger providers binding log handles to a resource, clock and optional export queue.
-/

public section

namespace Otel

/-- A logger provider holding the resource, clock and export queue shared by its loggers. -/
structure LoggerProvider where
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)
  sinks : List LogSink := []

namespace LoggerProvider

/-- Create a provider that enqueues log records onto the given export queue. -/
def new (resource : Resource) (queue : ExportQueue LogRecord)
    (clock : Clock := Clock.system) : LoggerProvider :=
  { resource := resource, clock := clock, queue := some queue }

/-- Create an inert provider with no export queue and a fixed clock. -/
def noop (resource : Resource := {}) : LoggerProvider :=
  { resource := resource, clock := Clock.fixed 0, queue := none }

/-- Create a provider that fans log records out to the given sinks over an optional clock. -/
def withSinks (resource : Resource) (sinks : List LogSink)
    (clock : Clock := Clock.system) : LoggerProvider :=
  { resource := resource, clock := clock, queue := none, sinks := sinks }

/-- Bound a logger to the provider's resource, clock, export queue and sinks under the given
scope. -/
def logger (provider : LoggerProvider) (scope : Scope := {}) : Logger :=
  { scope := scope
    resource := provider.resource
    clock := provider.clock
    queue := provider.queue
    sinks := provider.sinks }

end LoggerProvider

end Otel
