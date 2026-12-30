import std/[unittest, os, strutils]
import ../mini_ia

suite "mini IA oracle sniper":
  test "empacotamento ternario sem erro":
    let bytes = novaMiniIaSniper().pesosEmpacotados()
    check bytes.len == 2
    check desempacotarTernario(bytes, 10) ==
      @[1, 0, -1, 1, 1, 1, 0, 1, 0, 0]
  test "rate-limit nunca espera menos que a base":
    let a = novaMiniIaSniper().ajustar(MedidasSniper(
      rateLimit: true, streakRateLimit: 3, tentativas: 500),
      cooldownBaseSec = 360)
    check a.cooldownSec >= 360
    check a.cooldownSec <= 600
  test "sem dados mantem a base":
    let a = novaMiniIaSniper().ajustar(MedidasSniper(
      semCapacidade: true), cooldownBaseSec = 95)
    check a.cooldownSec == 95
    check a.timeoutHttpSec == 10
  test "limites sempre respeitados":
    let a = novaMiniIaSniper().ajustar(MedidasSniper(
      transiente: true, tentativas: 0), cooldownBaseSec = 30)
    check a.cooldownSec >= 30
    check a.timeoutHttpSec >= 5 and a.timeoutHttpSec <= 20
  test "aprendizado muda a saida":
    var ia = novaMiniIaSniper()
    let m = MedidasSniper(rateLimit: true, streakRateLimit: 4,
                          tentativas: 200)
    let antes = ia.ajustar(m, 200).cooldownSec
    ia.aprender(m, saida = 0, funcionou = false)
    ia.aprender(m, saida = 0, funcionou = false)
    check ia.ajustar(m, 200).cooldownSec != antes
  test "log persistente: aprender grava e carregar retoma":
    let log = getTempDir() / "mini_ia_log_test_oracle-arm-sniper-nim.log"
    removeFile(log)
    var ia = carregarMiniIaSniper(log)  # ausente = iniciais, sem crash
    check ia.pesos == novaMiniIaSniper().pesos
    let m = MedidasSniper(rateLimit: true, streakRateLimit: 4, tentativas: 200)
    ia.aprender(m, saida = 0, funcionou = false)
    ia.aprender(m, saida = 0, funcionou = false)
    let conteudo = readFile(log)
    check conteudo.contains("ts=")
    check conteudo.contains("entradas=")
    check conteudo.contains("ajuste=0")
    check conteudo.contains("resultado=ruim")
    check conteudo.contains("pesos=")
    let retomada = carregarMiniIaSniper(log)
    check retomada.pesos == ia.pesos
    check retomada.ajustar(m, 60).cooldownSec == ia.ajustar(m, 60).cooldownSec
    writeFile(log, conteudo & "linha corrompida pesos=zz\n")
    check carregarMiniIaSniper(log).pesos == ia.pesos
    removeFile(log)
  test "loop ligado: desfecho 429 grava log ruim e retoma":
    let log = getTempDir() / "mini_ia_loop_sniper.log"
    removeFile(log)
    var ia = carregarMiniIaSniper(log)
    let m = MedidasSniper(rateLimit: true, streakRateLimit: 4, tentativas: 200)
    ia.aprender(m, saida = 0, funcionou = false)  # tentativa tomou 429
    check readFile(log).contains("resultado=ruim")
    check carregarMiniIaSniper(log).pesos == ia.pesos
    removeFile(log)
