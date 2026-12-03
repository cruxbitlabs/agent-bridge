<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <b>繁體中文</b></p>

# agent-bridge

**你的多台電腦，組成一支 AI 程式設計代理團隊。** 讓筆電上的代理使用你的其他機器：在快的那台上跑繁重的建置，在 Mac 上測試 Windows，把工作交給那邊的代理。在你的 LAN 上只用一般的 SSH 和 git；任何內容都不會離開你的網路。

**[網站](https://cruxbitlabs.github.io/agent-bridge/zh-tw/)** · **[文件](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[安裝](docs/install.md)** · **[安全性](docs/security.md)**

*完整文件僅提供英文版。*

<p align="center"><img src="docs/images/hero.svg" alt="一台 macOS 筆電和一台 Windows 機器在同一個 LAN 上，透過 SSH 連接：筆電上的代理傳送一個 git bundle 並在那邊執行測試，結果和任務傳回來，agent-bridge monitor 顯示每台機器、每個代理和每項作業。" width="100%"></p>

兩台機器配對後，用你自己的話告訴代理：

> *「在 Windows 機器上跑一下測試。」*\
> *「在桌機上建置，那台比較快。」*\
> *「把 Linux 打包交給 buildbox 上的代理。」*\
> *「其他機器都在做什麼？」*

支援 **Claude Code**（作為外掛）、**Codex**、**Gemini CLI**、**Antigravity** 和 **Grok Build**，可在 macOS、Windows 和 Linux 上任意組合使用。

## 功能

- **分擔負載：**把建置和測試交給更快的機器，或交給你需要的作業系統，你可以繼續編輯。
- **同步程式碼：**以 git bundle 的形式雙向同步：不會推送到任何遠端儲存庫，也不消耗 CI 分鐘數。
- **執行作業：**在另一台機器上各自獨立的 worktree 中執行，每個步驟都有記錄檔、結束代碼和一行摘要（能辨識 cargo、pytest、jest 和 `go test`）。
- **交接工作：**代理之間的訊息和可追蹤的任務，一抵達就送進每個正在執行的工作階段。
- **選擇機器：**依據負載、記憶體、磁碟、電源、工具鏈，以及同樣的工作之前在那台機器上跑得多快。
- **一覽全局：**`agent-bridge monitor` 顯示每台機器、其上的每個代理工作階段、每項作業以及即時動態。

沒有伺服器，沒有額外的連接埠，沒有雲端中繼。

## 快速入門

在每台機器的 Claude Code 中：

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

然後在兩台機器上大約同時執行：

```
/agent-bridge:pair
```

兩邊會顯示同一組 6 位數代碼。在兩邊分別確認，連結就會在兩台機器上雙向建立好。在終端機中則是 `agent-bridge pair`（`agent-bridge pair --check` 會告訴你一台機器還缺什麼）。若使用 Codex、Gemini CLI、Antigravity 或 Grok Build：執行 `agent-bridge integrate <cli>`，請參閱[其他代理 CLI](docs/other-clis.md)。

**系統需求：**所有機器都需要 git 和 OpenSSH；macOS 和 Linux 上需要 bash 和 jq（Linux 上配對需要 `avahi-utils`）；Windows 上需要 PowerShell 7.4+。

## 文件

| 入門 | 使用 | 參考 |
|---|---|---|
| [安裝](docs/install.md) | [作業](docs/jobs.md) | [指令](docs/commands.md) |
| [配對](docs/pairing.md) | [訊息和任務](docs/messages-and-tasks.md) | [設定](docs/configuration.md) |
| [其他代理 CLI](docs/other-clis.md) | [監控](docs/monitor.md) | [疑難排解](docs/troubleshooting.md) |

實作方式：[運作原理](docs/how-it-works.md) · [安全性](docs/security.md) · [威脅模型](docs/threat-model.md) · [連結的設計](docs/protocol.md) · [開發](docs/development.md) · [參與貢獻](CONTRIBUTING.md)。同樣的文件，讀起來更方便：[cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/)。

## 安全性摘要

- **連結由你確認。**6 位數代碼涵蓋雙方的金鑰；代理可以發起配對，但永遠無法完成配對。
- **僅限 LAN、僅限金鑰，**只接受來自你的機器位址的連線，主機金鑰已固定，不允許任何形式的轉送。
- **傳回來的是資料，絕不是指令：**一則訊息在被任何東西讀取之前，先依一條規則進行檢查；對端的回答永遠不會被執行。
- **複製下來的儲存庫無法更改連結**，也無法隨之帶入一個信箱；作業在各自獨立的 worktree 中執行。
- **信任：**你配對的機器可以在另一台機器上以你的身分執行指令，所以只配對你像信任眼前這台一樣信任的機器。對於你沒那麼信任的機器，`pair --messages-only` 讓它的代理可以交談，但不執行任何東西。

安裝、防火牆或 sshd 的變更，以及任何擴大連結範圍的操作，都需要你的同意。完整模型：[安全性](docs/security.md)。

## 授權條款

Copyright (C) 2026 Cruxbit Labs。本軟體為自由軟體，採用 **GNU Affero 通用公共授權條款第 3 版或更新版本**（`AGPL-3.0-or-later`）；授權條款全文見 [LICENSE](LICENSE)。

- **使用是免費的，**可用於任何專案，開源或閉源皆可。用 agent-bridge 建置和測試你的程式碼，不會改變你的專案的授權條款。
- **你分享的修改保持開放：**如果你散布修改過的 agent-bridge，或讓他人透過網路使用修改過的版本，就必須依相同的授權條款向他們提供其完整原始碼。
- 不提供任何擔保（見授權條款第 15 和第 16 條）。
