# ⚡ Oracle ARM Capacity Sniper (Nim Nativo Zero-GC)

Sniper autônomo e contínuo para provisionamento de instâncias **A1.Flex (4 OCPU / 24GB RAM)** na Oracle Cloud Infrastructure (OCI São Paulo - `sa-saopaulo-1`).
Escrito em **Nim 2.2** com modelo de memória ORC (`--mm:orc`), substituindo a versão em Rust com 100% de paridade e consumindo menos de 3 MB de RAM.

🌐 **GitHub Pages Dashboard:** [https://kbelludoo.github.io/oracle-arm-sniper-nim/](https://kbelludoo.github.io/oracle-arm-sniper-nim/)

---

## 🎯 Especificações da Instância Alvo

- **Região:** São Paulo (BR East - `sa-saopaulo-1`)
- **Shape:** `VM.Standard.A1.Flex`
- **Recursos:** 2 a 4 OCPUs Ampere Altra / 12 a 24 GB RAM / 200 GB NVMe Boot Volume
- **Sistema Operacional:** Ubuntu 26.04 Minimal ARM64
- **Autenticação OCI:** Assinatura RSA-SHA256 PKCS#1 v1.5 com par de chaves `.pem`

---

## 🚀 Compilação Cruzada para Linux (via Zig)

```powershell
nim c --os:linux --cpu:amd64 --gcc.exe:zigcc-linux-gnu.bat --gcc.linkerexe:zigcc-linux-gnu.bat -d:ssl -d:release -o:oracle-arm-sniper-linux-nim main.nim
```

## 🛠️ Deploy na VPS (systemd)

```bash
sudo cp oracle-arm-sniper.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now oracle-arm-sniper
```

## Mini IA especialista (1,58 bit)

`mini_ia.nim` é uma mini IA que entende somente do sniper: não conversa, não cria instância e não gasta dinheiro. A partir do resultado da tentativa (rate-limit, sem capacidade, erro transitório), do streak de 429 e do total de tentativas, ela ajusta o cooldown entre tentativas dentro do limite 30–600 s — em rate-limit, nunca abaixo da base determinística anti-429 que o programa já calcula — e o timeout HTTP (limite 5–20 s). Pesos ternários -1/0/+1 empacotados 5 por byte; sem dados, mantém a base atual.

Log persistente: ao aprender, a mini IA anexa uma linha legível em `mini_ia.log` (`ts=<epoch> entradas=<csv normalizado> ajuste=<saída> resultado=bom|ruim pesos=<hex ternário>`), para IA ou programador ler depois; ao abrir, ela relê o log e retoma os pesos da última linha válida, sem perder o que coletou ao reiniciar. Para zerar o aprendizado, apague o `mini_ia.log` (ausente ou corrompido = pesos iniciais, sem erro). Ler o log não autoriza criar instância nem gastar. Aprendizado ligado no loop: cada tentativa registra o desfecho (429/transitório = ruim; sem capacidade/sucesso = bom) no log.


