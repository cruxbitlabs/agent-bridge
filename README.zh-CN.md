<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <b>简体中文</b> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**你的多台电脑，组成一支 AI 编程智能体团队。** 让笔记本上的智能体使用你的其他机器：在快的那台上跑繁重的构建，在 Mac 上测试 Windows，把工作交给那边的智能体。在你的 LAN 上只用普通的 SSH 和 git；任何内容都不会离开你的网络。

**[网站](https://cruxbitlabs.github.io/agent-bridge/zh-cn/)** · **[文档](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[安装](docs/install.md)** · **[安全](docs/security.md)**

*完整文档仅提供英文版。*

<p align="center"><img src="docs/images/hero.svg" alt="一台 macOS 笔记本和一台 Windows 机器在同一个 LAN 上，通过 SSH 相连：笔记本上的智能体发送一个 git bundle 并在那边运行测试，结果和任务传回来，agent-bridge monitor 显示每台机器、每个智能体和每个作业。" width="100%"></p>

两台机器配对后，用你自己的话告诉智能体：

> *“在 Windows 机器上跑一下测试。”*\
> *“在台式机上构建，那台更快。”*\
> *“把 Linux 打包交给 buildbox 上的智能体。”*\
> *“其他机器都在干什么？”*

支持 **Claude Code**（作为插件）、**Codex**、**Gemini CLI**、**Antigravity** 和 **Grok Build**，可在 macOS、Windows 和 Linux 上任意组合使用。

## 功能

- **分担负载：**把构建和测试交给更快的机器，或交给你需要的操作系统，你可以继续编辑。
- **同步代码：**以 git bundle 的形式双向同步：不会推送到任何远程仓库，也不消耗 CI 分钟数。
- **运行作业：**在另一台机器上各自独立的 worktree 中运行，每一步都有日志、退出码和一行摘要（能识别 cargo、pytest、jest 和 `go test`）。
- **交接工作：**智能体之间的消息和可跟踪的任务，一到达就送入每个正在运行的会话。
- **选择机器：**依据负载、内存、磁盘、电源、工具链，以及同样的工作之前在那台机器上跑得多快。
- **一览全局：**`agent-bridge monitor` 显示每台机器、其上的每个智能体会话、每个作业以及实时动态。

没有服务器，没有额外端口，没有云中继。

## 快速开始

在每台机器的 Claude Code 中：

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

然后在两台机器上大约同时运行：

```
/agent-bridge:pair
```

两边会显示同一个 6 位数字代码。在两边分别确认，链接就会在两台机器上双向建立好。在终端中则是 `agent-bridge pair`（`agent-bridge pair --check` 会告诉你一台机器还缺什么）。对于 Codex、Gemini CLI、Antigravity 或 Grok Build：运行 `agent-bridge integrate <cli>`，参见[其他智能体 CLI](docs/other-clis.md)。

**环境要求：**所有机器都需要 git 和 OpenSSH；macOS 和 Linux 上需要 bash 和 jq（Linux 上配对需要 `avahi-utils`）；Windows 上需要 PowerShell 7.4+。

## 文档

| 入门 | 使用 | 参考 |
|---|---|---|
| [安装](docs/install.md) | [作业](docs/jobs.md) | [命令](docs/commands.md) |
| [配对](docs/pairing.md) | [消息和任务](docs/messages-and-tasks.md) | [配置](docs/configuration.md) |
| [其他智能体 CLI](docs/other-clis.md) | [监控](docs/monitor.md) | [故障排除](docs/troubleshooting.md) |

实现方式：[工作原理](docs/how-it-works.md) · [安全](docs/security.md) · [威胁模型](docs/threat-model.md) · [链接的设计](docs/protocol.md) · [开发](docs/development.md) · [参与贡献](CONTRIBUTING.md)。同样的文档，读起来更方便：[cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/)。

## 安全概要

- **链接由你确认。**6 位数字代码涵盖双方的密钥；智能体可以发起配对，但永远无法完成配对。
- **仅限 LAN、仅限密钥，**只接受来自你的机器地址的连接，主机密钥已固定，不允许任何形式的转发。
- **传回来的是数据，绝不是指令：**一条消息在被任何东西读取之前，先按一条规则进行检查；对端的回答永远不会被执行。
- **克隆下来的仓库无法更改链接**，也无法随之带入一个邮箱；作业在各自独立的 worktree 中运行。
- **信任：**你配对的机器可以在另一台机器上以你的身份运行命令，所以只配对你像信任眼前这台一样信任的机器。对于你不那么信任的机器，`pair --messages-only` 让它的智能体可以交流，但不运行任何东西。

安装、防火墙或 sshd 的更改，以及任何扩大链接范围的操作，都需要你的同意。完整模型：[安全](docs/security.md)。

## 许可证

Copyright (C) 2026 Cruxbit Labs。本软件是自由软件，采用 **GNU Affero 通用公共许可证第 3 版或更高版本**（`AGPL-3.0-or-later`）；许可证文本见 [LICENSE](LICENSE)。

- **使用是免费的，**可用于任何项目，开源或闭源均可。用 agent-bridge 构建和测试你的代码，不会改变你的项目的许可证。
- **你分享的修改保持开放：**如果你分发修改过的 agent-bridge，或让他人通过网络使用修改过的版本，就必须按相同的许可证向他们提供其完整源代码。
- 不提供任何担保（见许可证第 15 和第 16 条）。
