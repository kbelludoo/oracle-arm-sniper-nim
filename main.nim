import std/[os, osproc, streams, strutils, json, times, httpclient, base64, asyncdispatch, asynchttpserver, options]

type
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
    lastAttemptTime*: string
    lastMessage*: string
    createdInstance*: Option[InstanceInfo]

proc newSniperState*(): SniperState =
  result = SniperState(
    totalAttempts: 0,
    lastAttemptTime: "",
    lastMessage: "Inicializando Sniper...",
    createdInstance: none(InstanceInfo)
  )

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

proc attemptLaunch(cfg: SniperConfig, state: SniperState, ad: string): Future[bool] {.async.} =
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
    echo "⚠️ [Sniper] ", state.lastMessage
    return false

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
    if resp.status.startsWith("200") or resp.status.startsWith("201"):
      echo "🎉 [SNIPER SUCESSO] INSTÂNCIA CRIADA COM SUCESSO!"
      state.lastMessage = "🎉 SUCESSO! Instância A1.Flex provisionada na Oracle Cloud SP!"
      return true
    else:
      let j = try: parseJson(respBody) except CatchableError: newJObject()
      let msg = j{"message"}.getStr(resp.status)
      state.lastMessage = "Tentativa #" & $state.totalAttempts & " em " & ad & ": " & msg
      echo "⏳ [Sniper #", state.totalAttempts, "] ", msg
  except CatchableError as e:
    state.lastMessage = "Erro de conexão: " & e.msg
    echo "⚠️ [Sniper] ", state.lastMessage

  return false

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
        "last_attempt": state.lastAttemptTime,
        "status_message": state.lastMessage,
        "target": "Ubuntu 26.04 ARM (2 OCPUs, 12GB RAM, 200GB NVMe)"
      }
      await req.respond(Http200, $body, headers)
    else:
      headers["Content-Type"] = "text/html; charset=utf-8"
      let html = """<!DOCTYPE html><html><head><meta charset="utf-8"><title>Oracle ARM Sniper (Nim)</title></head>
      <body style="background:#090d16; color:#f0f6fc; font-family:monospace; padding:30px;">
        <h2>⚡ ORACLE ARM CAPACITY SNIPER (NIM NATIVO)</h2>
        <p>Alvo: <b>Ubuntu ARM (2 OCPUs, 12 GB RAM, 200 GB NVMe) em São Paulo</b></p>
        <p>Tentativas Realizadas: <b>""" & $state.totalAttempts & """</b></p>
        <p>Último Status: <i>""" & state.lastMessage & """</i></p>
      </body></html>"""
      await req.respond(Http200, html, headers)

  echo "🌐 [Sniper Dashboard] Online em http://0.0.0.0:", port
  await server.serve(Port(port), cb, "0.0.0.0")

proc main() =
  echo "================================================================================"
  echo "       ⚡ ORACLE ARM CAPACITY SNIPER — 100% NIM NATIVO (ZERO-GC ORC) ⚡        "
  echo "      Alvo: São Paulo A1.Flex (2 OCPUs, 12 GB RAM, 200 GB NVMe) • < 3MB RAM     "
  echo "================================================================================"

  let cfg = defaultSniperConfig()
  let state = newSniperState()
  let port = try: parseInt(getEnv("SNIPER_PORT", "8096")) except CatchableError: 8096
  asyncCheck startHttpServer(state, port)

  proc sniperLoop() {.async.} =
    while true:
      for ad in cfg.ads:
        let success = await attemptLaunch(cfg, state, ad)
        if success:
          echo "🏆 Instância adquirida! Finalizando ciclo de sniping."
          return
        await sleepAsync(45_000) # Checa a cada 45 segundos

  asyncCheck sniperLoop()
  runForever()

when isMainModule:
  main()
