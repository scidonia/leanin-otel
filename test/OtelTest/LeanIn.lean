import OtelTest.LeanIn.Harness
import OtelTest.LeanIn.Context
import OtelTest.LeanIn.Propagation
import OtelTest.LeanIn.Async
import OtelTest.LeanIn.Active
import OtelTest.LeanIn.EAsync
import OtelTest.LeanIn.Pinned
import OtelTest.LeanIn.Service
import OtelTest.LeanIn.Inert

namespace OtelTest

def checkLeanIn (h : Harness) : IO Unit := do
  checkLeanInContext h
  checkLeanInPropagation h
  checkLeanInAsync h
  checkLeanInActive h
  checkLeanInEAsync h
  checkLeanInPinned h
  checkLeanInService h
  checkLeanInInert h

end OtelTest
