<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <b>Português</b> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**Seus computadores, trabalhando como uma só equipe de agentes de programação com IA.** Deixe o agente do seu notebook usar suas outras máquinas:
rode os builds pesados na mais rápida, teste no Windows a partir de um Mac e passe trabalho para o agente de lá. Só SSH e git
na sua LAN; nada sai da sua rede.

**[Site](https://cruxbitlabs.github.io/agent-bridge/pt-br/)** · **[Documentação](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[Instalação](docs/install.md)** · **[Segurança](docs/security.md)**

*A documentação completa está em inglês.*

<p align="center"><img src="docs/images/hero.svg" alt="Um notebook macOS e uma máquina Windows na mesma LAN, ligados por SSH: o agente do notebook envia um git bundle e roda os testes lá, os resultados e as tarefas voltam, e o agent-bridge monitor mostra cada máquina, agente e job." width="100%"></p>

Depois que duas máquinas estão pareadas, peça ao seu agente com as suas palavras:

> *"Roda os testes na máquina Windows."*\
> *"Compila isso no desktop, é mais rápido."*\
> *"Passa o empacotamento do Linux para o agente do buildbox."*\
> *"O que as outras máquinas estão fazendo?"*

Funciona com **Claude Code** (como plugin), **Codex**, **Gemini CLI**, **Antigravity** e **Grok Build**, no macOS,
Windows e Linux em qualquer combinação.

## O que ele faz

- **Delega** builds e testes para a máquina mais rápida, ou para o sistema operacional de que você precisa, enquanto você continua editando.
- **Sincroniza o código** nos dois sentidos como git bundles: nada é enviado por push a um remoto e nenhum minuto de CI é gasto.
- **Roda jobs** em um worktree próprio na outra máquina, com um log, um código de saída e um resumo de uma linha por etapa
  (cargo, pytest, jest e `go test` são entendidos).
- **Passa trabalho adiante:** mensagens e tarefas acompanhadas entre agentes, entregues em cada sessão em andamento assim que chegam.
- **Escolhe a máquina** por carga, memória, disco, energia, toolchains e pela rapidez com que o mesmo trabalho rodou lá antes.
- **Mostra tudo:** `agent-bridge monitor` mostra cada máquina, cada sessão de agente nela, cada job e um feed ao vivo.

Sem servidor, sem porta extra, sem relay na nuvem.

## Início rápido

Em cada máquina, no Claude Code:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Depois, nas duas máquinas mais ou menos ao mesmo tempo:

```
/agent-bridge:pair
```

As duas mostram o mesmo código de 6 dígitos. Confirme em cada uma, e o link fica configurado nas duas, nos dois sentidos. Pelo
terminal é `agent-bridge pair` (e `agent-bridge pair --check` diz o que ainda falta em uma máquina). Para Codex,
Gemini CLI, Antigravity ou Grok Build: `agent-bridge integrate <cli>`, veja [Outras CLIs de agentes](docs/other-clis.md).

**Requisitos:** git e OpenSSH em todas; bash e jq no macOS e no Linux (`avahi-utils` no Linux para o pareamento);
PowerShell 7.4+ no Windows.

## Documentação

| Primeiros passos | Uso | Referência |
|---|---|---|
| [Instalação](docs/install.md) | [Jobs](docs/jobs.md) | [Comandos](docs/commands.md) |
| [Pareamento](docs/pairing.md) | [Mensagens e tarefas](docs/messages-and-tasks.md) | [Configuração](docs/configuration.md) |
| [Outras CLIs de agentes](docs/other-clis.md) | [Monitor](docs/monitor.md) | [Solução de problemas](docs/troubleshooting.md) |

Como é feito: [Como funciona](docs/how-it-works.md) · [Segurança](docs/security.md) ·
[Modelo de ameaças](docs/threat-model.md) · [O design do link](docs/protocol.md) · [Desenvolvimento](docs/development.md) · [Como contribuir](CONTRIBUTING.md).
A mesma documentação, mais fácil de ler: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## Segurança em resumo

- **Você confirma o link.** O código de 6 dígitos cobre as chaves dos dois lados; um agente pode iniciar um pareamento, mas nunca concluir
  um.
- **Só LAN e só com chaves,** apenas a partir dos endereços da sua máquina, chaves de host fixadas, sem encaminhamento de nenhum tipo.
- **O que volta são dados, nunca instruções:** uma mensagem é verificada contra uma regra antes que qualquer coisa a leia,
  e a resposta de um par nunca é executada.
- **Um repositório clonado não pode mudar o link** nem trazer uma caixa de mensagens junto; os jobs rodam em worktrees próprios.
- **Confiança:** uma máquina que você pareia pode executar comandos como você na outra, então pareie só máquinas em que você confia tanto quanto
  na que está usando. Para uma em que você confia menos, `pair --messages-only` deixa os agentes dela conversarem sem executar nada.

Instalações, mudanças de firewall ou de sshd e qualquer ampliação do link precisam da sua aprovação. O modelo completo: [Segurança](docs/security.md).

## Licença

Copyright (C) 2026 Cruxbit Labs. Software livre sob a **GNU Affero General Public License, versão 3 ou posterior**
(`AGPL-3.0-or-later`); o texto está em [LICENSE](LICENSE).

- **Usar é gratuito,** em qualquer projeto, aberto ou fechado. Usar o agent-bridge para compilar e testar o seu código não muda
  a licença do seu projeto.
- **As mudanças que você compartilha continuam abertas:** se você distribuir um agent-bridge modificado, ou deixar outras pessoas usarem um pela rede,
  o código-fonte completo dele precisa estar disponível para elas sob a mesma licença.
- Sem garantia (seções 15 e 16 da licença).
