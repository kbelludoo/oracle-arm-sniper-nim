import std/[options]
import ../main

proc runTests() =
  doAssert classifyOciResponse("200 OK", "", "{}") == loSuccess
  doAssert classifyOciResponse("201 Created", "", "{}") == loSuccess
  doAssert classifyOciResponse("429 Too Many Requests", "Too many requests for the tenant", "") == loRateLimited
  doAssert classifyOciResponse("500 Internal Server Error", "", """{"code":"TooManyRequests","message":"Too many requests for the tenant"}""") == loRateLimited
  doAssert classifyOciResponse("500 Internal Server Error", "Out of host capacity.", """{"code":"InternalError","message":"Out of host capacity."}""") == loOutOfCapacity
  doAssert classifyOciResponse("503 Service Unavailable", "Service unavailable", "") == loTransientError

  doAssert computeCooldownSec(loSuccess, 0, 50) == 0
  doAssert computeCooldownSec(loOutOfCapacity, 0, 0) == 75
  doAssert computeCooldownSec(loOutOfCapacity, 0, 100) == 115
  doAssert computeCooldownSec(loRateLimited, 1, 0) == 180
  doAssert computeCooldownSec(loRateLimited, 1, 100) == 240
  doAssert computeCooldownSec(loRateLimited, 2, 0) == 360
  doAssert computeCooldownSec(loRateLimited, 3, 100) == 600
  doAssert computeCooldownSec(loTransientError, 0, 0) == 30
  doAssert computeCooldownSec(loTransientError, 0, 100) == 60

  let parsed = parseCreatedInstance("""{"id":"ocid1.instance.oc1.sa-saopaulo-1.abc","lifecycleState":"PROVISIONING"}""")
  doAssert parsed.isSome
  doAssert parsed.get().id == "ocid1.instance.oc1.sa-saopaulo-1.abc"
  doAssert parsed.get().state == "PROVISIONING"
  doAssert parseCreatedInstance("{}").isNone

  echo "PASS: all sniper cooldown and classification tests passed"

when isMainModule:
  runTests()
