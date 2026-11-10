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
