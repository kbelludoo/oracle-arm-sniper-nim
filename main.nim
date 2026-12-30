import std/[os, osproc, streams, strutils, json, times, httpclient, base64, asyncdispatch, asynchttpserver, options, random]
import mini_ia

type
  LaunchOutcome* = enum
    loSuccess
    loRateLimited
    loOutOfCapacity
    loTransientError

  InstanceInfo* = object
    id*: string
    publicIp*: string
    privateIp*: string
    state*: string

  SniperConfig* = object
    region*: string
    tenancyId*: string
    userId*: string
    fingerprint*: string
    keyPath*: string
    compartmentId*: string
    subnetId*: string
    imageId*: string
    sshKey*: string
    ads*: seq[string]

  SniperState* = ref object
    totalAttempts*: uint64
    rateLimitHits*: uint64
    consecutiveRateLimits*: int
    nextCheckSec*: int
    lastAttemptTime*: string
    lastMessage*: string
    createdInstance*: Option[InstanceInfo]

proc newSniperState*(): SniperState =
  result = SniperState(
    totalAttempts: 0,
    rateLimitHits: 0,
    consecutiveRateLimits: 0,
    nextCheckSec: 0,
    lastAttemptTime: "",
    lastMessage: "Inicializando Sniper...",
    createdInstance: none(InstanceInfo)
  )

func classifyOciResponse*(httpStatus, message, rawBody: string): LaunchOutcome =
  ## Classifies an OCI LaunchInstance response into a deterministic retry outcome.
  if httpStatus.startsWith("200") or httpStatus.startsWith("201"):
    return loSuccess
  let msgLower = message.toLowerAscii()
  let bodyLower = rawBody.toLowerAscii()
  if httpStatus.startsWith("429") or
     "too many requests" in msgLower or
     "toomanyrequests" in bodyLower or
     "too many requests" in bodyLower:
    return loRateLimited
  if "out of host capacity" in msgLower or "out of host capacity" in bodyLower:
    return loOutOfCapacity
  return loTransientError

func computeCooldownSec*(outcome: LaunchOutcome, consecutiveRateLimits, randPercent: int): int =
  ## Computes the sleep duration in seconds based on outcome and rate-limit streak.
  let pct = clamp(randPercent, 0, 100)
  case outcome
  of loSuccess:
    result = 0
  of loOutOfCapacity:
    # 75s..115s jitter avoids OCI 429 burst bucket while maintaining steady capacity checks
    result = 75 + (pct * 40) div 100
  of loRateLimited:
    let streak = max(consecutiveRateLimits, 1)
    let baseSec = 180 + (pct * 60) div 100
    let multiplier = 1 shl min(streak - 1, 2)
    result = min(baseSec * multiplier, 600)
  of loTransientError:
    result = 30 + (pct * 30) div 100

proc parseCreatedInstance*(rawBody: string): Option[InstanceInfo] =
  ## Extracts created instance metadata from an OCI 200/201 JSON payload when present.
  try:
    let j = parseJson(rawBody)
    let id = j{"id"}.getStr("")
    if id.len == 0:
      return none(InstanceInfo)
    result = some(InstanceInfo(
      id: id,
      publicIp: j{"publicIp"}.getStr(""),
      privateIp: j{"privateIp"}.getStr(""),
      state: j{"lifecycleState"}.getStr("PROVISIONING")
    ))
  except CatchableError:
    result = none(InstanceInfo)

proc defaultSniperConfig(): SniperConfig =
  result.region = "sa-saopaulo-1"
  result.tenancyId = "ocid1.tenancy.oc1..aaaaaaaagqnk2dmiakcslalb62zdjaqktp74g5ktvyqamrizu2cimxoeij5q"
  result.userId = "ocid1.user.oc1..aaaaaaaavw35prmrdzh3r4tyomphzni7jb3ornnfninipwwgzkgdsgzqfpja"
  result.fingerprint = "32:10:91:56:8a:0d:23:08:bb:69:41:78:dd:74:24:64"
  result.compartmentId = result.tenancyId
  result.subnetId = "ocid1.subnet.oc1.sa-saopaulo-1.aaaaaaaamhykqtiezgqujpjb3qwpt7sx6be7kduziztuf5q7g5jdjgk3vxga"
  result.imageId = "ocid1.image.oc1.sa-saopaulo-1.aaaaaaaamgy43642gy2ta7pdh6etf6ye5kspe5u5bvj4hxvhrgjqwi3lohkq"
  result.sshKey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDSx8Loag4kbo5jj2p4+REZzO6TanBxPDTKyCavdIQKKcIfoyVJgS7cnNAIfEZdV5S5jbH7xmOXGz5B3EXJngScCAHawyve2MPyR6C1z/UNduhsR4PvHlyWldvVLvT1lNXjGIwVGh21maVHPdFK2YHA1up7Zx3ttfyqSzxQX19/gyx805DLTm5EA7MF1ja6p8J4N6JACqnfTMVTkDwKUNNSxOXdCuYh3IZkDgJ9QdGhHm8D7OwmvyZdzgrZ2F5q8upP1F1b3F80gh9XMJaLJFK5xUFzWJykudFiqz5sRUUVU/LlUjsEKQjPFtXtlsbL1XKv1tDbhHO8wouTI5EQxdT5"
  result.ads = @["vzaS:SA-SAOPAULO-1-AD-1"]

  let envKey = getEnv("OCI_KEY_PATH", "")
  if envKey.len > 0 and fileExists(envKey):
    result.keyPath = envKey
  else:
    let candidates = [
      "saopaulo_key.pem",
      "C:\\Users\\kbell\\.oci\\saopaulo_key.pem",
      "/home/ubuntu/.oci/saopaulo_key.pem"
    ]
    for c in candidates:
      if fileExists(c):
        result.keyPath = c
        break

proc signString(keyPath, stringToSign: string): string =
  # Assina com RSA SHA256 usando OpenSSL CLI compatível sem vazar processos zumbis
  try:
    var p = startProcess("openssl", args = ["dgst", "-sha256", "-sign", keyPath], options = {poUsePath})
    try:
      p.inputStream.write(stringToSign)
      p.inputStream.close()
      let sigBinary = p.outputStream.readAll()
      discard p.waitForExit()
      return encode(sigBinary).strip()
    finally:
      p.close()
  except CatchableError as e:
    echo "❌ Erro ao assinar com OpenSSL: ", e.msg
    return ""

proc buildOciAuth(cfg: SniperConfig, httpMethod, pathQuery, host, dateStr: string, body: string): tuple[authHeader, sha256B64: string] =
  # Gera SHA256 do body sem vazar processos zumbis
  let hashCmd = startProcess("openssl", args = ["dgst", "-sha256", "-binary"], options = {poUsePath})
  var shaBinary = ""
  try:
    hashCmd.inputStream.write(body)
    hashCmd.inputStream.close()
    shaBinary = hashCmd.outputStream.readAll()
    discard hashCmd.waitForExit()
  finally:
    hashCmd.close()
  let sha256B64 = encode(shaBinary).strip()

  let cl = body.len
  let stringToSign = "(request-target): " & httpMethod.toLowerAscii() & " " & pathQuery & "\n" &
                     "date: " & dateStr & "\n" &
                     "host: " & host & "\n" &
                     "content-length: " & $cl & "\n" &
                     "content-type: application/json\n" &
                     "x-content-sha256: " & sha256B64

  let sigB64 = signString(cfg.keyPath, stringToSign)
  let keyId = cfg.tenancyId & "/" & cfg.userId & "/" & cfg.fingerprint
  let headersList = "(request-target) date host content-length content-type x-content-sha256"
  let authHeader = "Signature version=\"1\",keyId=\"" & keyId & "\",algorithm=\"rsa-sha256\",headers=\"" & headersList & "\",signature=\"" & sigB64 & "\""
  return (authHeader, sha256B64)

proc attemptLaunch(cfg: SniperConfig, state: SniperState, ad: string): Future[LaunchOutcome] {.async.} =
  state.totalAttempts.inc()
  state.lastAttemptTime = $now()

  let host = "iaas." & cfg.region & ".oraclecloud.com"
  let pathQuery = "/20160918/instances"
  let url = "https://" & host & pathQuery

  let payload = %*{
    "compartmentId": cfg.compartmentId,
    "availabilityDomain": ad,
    "displayName": "oracle-arm-saopaulo-nim",
    "shape": "VM.Standard.A1.Flex",
    "shapeConfig": {
      "ocpus": 2.0,
      "memoryInGBs": 12.0
    },
    "sourceDetails": {
      "sourceType": "image",
      "imageId": cfg.imageId,
      "bootVolumeSizeInGBs": 200
    },
    "createVnicDetails": {
      "subnetId": cfg.subnetId,
      "assignPublicIp": true,
      "displayName": "primary-vnic"
    },
    "metadata": {
      "ssh_authorized_keys": cfg.sshKey
    }
  }

  let bodyStr = $payload
  let dateStr = now().utc().format("ddd, dd MMM yyyy HH:mm:ss 'GMT'")

  if cfg.keyPath.len == 0 or not fileExists(cfg.keyPath):
    state.lastMessage = "Aguardando chave PEM válida (.oci/saopaulo_key.pem)"
    return loTransientError

  let (authHeader, sha256B64) = buildOciAuth(cfg, "post", pathQuery, host, dateStr, bodyStr)

  var client = newAsyncHttpClient()
  defer: client.close()
  client.timeout = 10_000

  client.headers = newHttpHeaders([
    ("date", dateStr),
    ("host", host),
    ("content-type", "application/json"),
    ("content-length", $bodyStr.len),
    ("x-content-sha256", sha256B64),
    ("Authorization", authHeader)
  ])

  try:
    let resp = await client.post(url, bodyStr)
    let respBody = await resp.body
    let j = try: parseJson(respBody) except CatchableError: newJObject()
    let msg = j{"message"}.getStr(resp.status)
    let outcome = classifyOciResponse(resp.status, msg, respBody)

    case outcome
    of loSuccess:
      state.consecutiveRateLimits = 0
      state.createdInstance = parseCreatedInstance(respBody)
      state.lastMessage = "🎉 SUCESSO! Instância A1.Flex provisionada na Oracle Cloud SP!"
      echo "🎉 [SNIPER SUCESSO] INSTÂNCIA CRIADA COM SUCESSO!"
      if state.createdInstance.isSome:
        echo "🆔 OCID: ", state.createdInstance.get().id
      echo "Resposta OCI: ", respBody
      stdout.flushFile()
      return loSuccess
    of loRateLimited:
      state.rateLimitHits.inc()
      state.consecutiveRateLimits.inc()
      state.lastMessage = "Rate-limit 429 (streak=" & $state.consecutiveRateLimits & "): " & msg
      return loRateLimited
    of loOutOfCapacity:
      state.consecutiveRateLimits = 0
      state.lastMessage = "Tentativa #" & $state.totalAttempts & " em " & ad & ": " & msg
      return loOutOfCapacity
    of loTransientError:
      state.lastMessage = "Tentativa #" & $state.totalAttempts & " (" & resp.status & "): " & msg
      return loTransientError
  except CatchableError as e:
    state.lastMessage = "Erro de conexão: " & e.msg
    return loTransientError

proc startHttpServer(state: SniperState, port: int) {.async.} =
  var server = newAsyncHttpServer()

  proc cb(req: Request) {.async, gcsafe.} =
    var headers = newHttpHeaders([
      ("Access-Control-Allow-Origin", "*"),
      ("X-Content-Type-Options", "nosniff"),
      ("X-Frame-Options", "DENY"),
      ("Content-Type", "application/json; charset=utf-8")
    ])

    if req.url.path == "/health" or req.url.path == "/livez":
      await req.respond(Http200, "{\"status\":\"ok\"}", headers)
    elif req.url.path == "/status.json" or req.url.path == "/api/status":
      let body = %*{
        "engine": "Native Nim 2.2 ORC",
        "total_attempts": state.totalAttempts,
        "rate_limit_hits": state.rateLimitHits,
        "consecutive_rate_limits": state.consecutiveRateLimits,
        "next_check_sec": state.nextCheckSec,
        "last_attempt": state.lastAttemptTime,
        "status_message": state.lastMessage,
        "created_instance": if state.createdInstance.isSome: %state.createdInstance.get() else: newJNull(),
        "target": "Ubuntu 26.04 ARM (2 OCPUs, 12GB RAM, 200GB NVMe)"
      }
      await req.respond(Http200, $body, headers)
    else:
      headers["Content-Type"] = "text/html; charset=utf-8"
      let html = """<!DOCTYPE html><html><head><meta charset="utf-8"><title>Oracle ARM Sniper (Nim)</title></head>
      <body style="background:#090d16; color:#f0f6fc; font-family:monospace; padding:30px;">
        <h2>⚡ ORACLE ARM CAPACITY SNIPER (NIM NATIVO)</h2>
        <p>Alvo: <b>Ubuntu ARM (2 OCPUs, 12 GB RAM, 200 GB NVMe) em São Paulo</b></p>
        <p>Tentativas Realizadas: <b>""" & $state.totalAttempts & """</b> | Rate Limits (429): <b>""" & $state.rateLimitHits & """</b></p>
        <p>Último Status: <i>""" & state.lastMessage & """</i></p>
      </body></html>"""
      await req.respond(Http200, html, headers)

  echo "🌐 [Sniper Dashboard] Online em http://0.0.0.0:", port
  stdout.flushFile()
  await server.serve(Port(port), cb, "0.0.0.0")

proc main() =
  echo "================================================================================"
  echo "       ⚡ ORACLE ARM CAPACITY SNIPER — 100% NIM NATIVO (ZERO-GC ORC) ⚡        "
  echo "      Alvo: São Paulo A1.Flex (2 OCPUs, 12 GB RAM, 200 GB NVMe) • < 3MB RAM     "
  echo "================================================================================"
  stdout.flushFile()

  let cfg = defaultSniperConfig()
  let state = newSniperState()
  let port = try: parseInt(getEnv("SNIPER_PORT", "8096")) except CatchableError: 8096
  asyncCheck startHttpServer(state, port)

  proc sniperLoop() {.async.} =
    var rng = initRand(epochTime().int64)
    var iaSniper = carregarMiniIaSniper()
    while true:
      for ad in cfg.ads:
        let outcome = await attemptLaunch(cfg, state, ad)
        # Sinal real do loop: desfecho da tentativa. Sem 429 o
        # cooldown funcionou; 429/transiente e ruim. Nao cria
        # instancia nem gasta: so aprende dentro do limite.
        let medidas = MedidasSniper(
          rateLimit: outcome == loRateLimited,
          semCapacidade: outcome == loOutOfCapacity,
          transiente: outcome == loTransientError,
          streakRateLimit: state.consecutiveRateLimits,
          tentativas: int(state.totalAttempts))
        iaSniper.aprender(medidas, saida = 0,
          funcionou = outcome in [loSuccess, loOutOfCapacity])
        if outcome == loSuccess:
          echo "🏆 Instância adquirida! Finalizando ciclo de sniping."
          stdout.flushFile()
          return
        let baseWaitSec = computeCooldownSec(outcome, state.consecutiveRateLimits, rng.rand(100))
        # Mini IA especialista ajusta o cooldown dentro do limite;
        # em rate-limit nunca espera menos que a base anti-429.
        let waitSec = iaSniper.ajustar(medidas,
          cooldownBaseSec = baseWaitSec).cooldownSec
        state.nextCheckSec = waitSec
        case outcome
        of loRateLimited:
          echo "⚠️ [Sniper #", state.totalAttempts, "] Rate-limit 429 (streak=", state.consecutiveRateLimits, "). Cooldown de ", waitSec, "s..."
        of loOutOfCapacity:
          echo "⏳ [Sniper #", state.totalAttempts, "] Out of host capacity. Próxima checagem em ", waitSec, "s..."
        of loTransientError:
          echo "⚠️ [Sniper #", state.totalAttempts, "] ", state.lastMessage, " | Próxima checagem em ", waitSec, "s..."
        of loSuccess:
          discard
        stdout.flushFile()
        await sleepAsync(waitSec * 1000)

  asyncCheck sniperLoop()
  runForever()

when isMainModule:
  main()
