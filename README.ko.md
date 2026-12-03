<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <b>한국어</b> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**내 컴퓨터들을 하나의 AI 코딩 에이전트 팀으로.** 노트북의 에이전트가 다른 머신을 사용할 수 있게 합니다. 무거운 빌드는 빠른 머신에서 실행하고, Mac에서 Windows 테스트를 돌리고, 작업을 그쪽 에이전트에게 넘길 수 있습니다. LAN 위의 평범한 SSH와 git만 사용하며, 네트워크 밖으로는 아무것도 나가지 않습니다.

**[웹사이트](https://cruxbitlabs.github.io/agent-bridge/ko/)** · **[문서](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[설치](docs/install.md)** · **[보안](docs/security.md)**

*전체 문서는 영어로 되어 있습니다.*

<p align="center"><img src="docs/images/hero.svg" alt="하나의 LAN에서 SSH로 연결된 macOS 노트북과 Windows 머신. 노트북의 에이전트가 git 번들을 보내 그쪽에서 테스트를 실행하고, 결과와 태스크가 돌아오며, agent-bridge monitor에 모든 머신, 에이전트, 작업이 표시됩니다." width="100%"></p>

두 머신을 페어링하고 나면, 에이전트에게 평소 말투로 요청하면 됩니다.

> *"Windows 머신에서 테스트 돌려줘."*\
> *"이거 데스크톱에서 빌드해줘, 거기가 더 빨라."*\
> *"Linux 패키징은 buildbox에 있는 에이전트한테 넘겨줘."*\
> *"다른 머신들은 지금 뭐 하고 있어?"*

**Claude Code**(플러그인으로), **Codex**, **Gemini CLI**, **Antigravity**, **Grok Build**와 함께 작동하며, macOS, Windows, Linux를 어떤 조합으로든 사용할 수 있습니다.

## 하는 일

- 빌드와 테스트를 더 빠른 머신이나 필요한 OS로 **오프로드**하고, 그동안 계속 편집할 수 있습니다.
- git 번들로 **코드를 양방향 동기화**합니다. 원격 저장소에는 아무것도 push되지 않고, CI 시간도 쓰지 않습니다.
- 다른 머신에서 전용 worktree로 **작업을 실행**하며, 단계마다 로그, 종료 코드, 한 줄 요약을 남깁니다(cargo, pytest, jest, `go test`의 출력을 이해합니다).
- **작업 인계:** 에이전트 간 메시지와 추적되는 태스크가 도착하는 즉시 실행 중인 각 세션으로 전달됩니다.
- 부하, 메모리, 디스크, 전원, 툴체인, 그리고 같은 작업이 이전에 그곳에서 얼마나 빨리 실행됐는지를 기준으로 **머신을 고릅니다**.
- **모든 것을 한눈에:** `agent-bridge monitor`가 모든 머신, 각 머신의 모든 에이전트 세션, 모든 작업과 실시간 피드를 보여줍니다.

서버도, 추가 포트도, 클라우드 중계도 없습니다.

## 빠른 시작

각 머신의 Claude Code에서:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

그런 다음 두 머신에서 거의 동시에:

```
/agent-bridge:pair
```

양쪽에 같은 6자리 코드가 표시됩니다. 각각에서 확인하면 두 머신 모두에 양방향 링크가 설정됩니다. 터미널에서는 `agent-bridge pair`입니다(`agent-bridge pair --check`는 해당 머신에 아직 무엇이 필요한지 알려줍니다). Codex, Gemini CLI, Antigravity, Grok Build의 경우 `agent-bridge integrate <cli>`를 사용합니다. [다른 에이전트 CLI](docs/other-clis.md)를 참고하세요.

**요구 사항:** 모든 머신에 git과 OpenSSH. macOS와 Linux에는 bash와 jq(Linux에서 페어링하려면 `avahi-utils`). Windows에는 PowerShell 7.4 이상.

## 문서

| 시작하기 | 사용하기 | 레퍼런스 |
|---|---|---|
| [설치](docs/install.md) | [작업](docs/jobs.md) | [명령어](docs/commands.md) |
| [페어링](docs/pairing.md) | [메시지와 태스크](docs/messages-and-tasks.md) | [설정](docs/configuration.md) |
| [다른 에이전트 CLI](docs/other-clis.md) | [모니터](docs/monitor.md) | [문제 해결](docs/troubleshooting.md) |

구조에 대해: [작동 방식](docs/how-it-works.md) · [보안](docs/security.md) · [위협 모델](docs/threat-model.md) · [링크의 설계](docs/protocol.md) · [개발](docs/development.md) · [기여하기](CONTRIBUTING.md). 같은 문서를 더 읽기 쉽게: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## 보안 요약

- **링크는 사용자가 확인합니다.** 6자리 코드는 양쪽의 키를 모두 포괄합니다. 에이전트는 페어링을 시작할 수는 있지만 완료할 수는 절대 없습니다.
- **LAN 전용, 키 인증 전용.** 사용자 머신의 주소에서만 접속을 받고, 호스트 키는 고정되며, 어떤 종류의 포워딩도 없습니다.
- **돌아오는 것은 데이터일 뿐, 절대 지시가 아닙니다:** 메시지는 무엇이든 읽기 전에 하나의 규칙에 따라 검사되며, 상대의 응답은 절대 실행되지 않습니다.
- **클론한 저장소는 링크를 변경할 수 없고** 메일박스를 함께 가져올 수도 없습니다. 작업은 각자의 worktree에서 실행됩니다.
- **신뢰:** 페어링한 머신은 다른 쪽 머신에서 사용자 권한으로 명령을 실행할 수 있습니다. 따라서 지금 쓰고 있는 머신만큼 신뢰하는 머신과만 페어링하세요. 신뢰도가 낮은 머신에는 `pair --messages-only`를 쓰면 에이전트끼리 대화만 하고 아무것도 실행하지 않습니다.

설치, 방화벽이나 sshd 변경, 그리고 링크 범위를 넓히는 모든 작업에는 사용자의 승인이 필요합니다. 전체 모델: [보안](docs/security.md).

## 라이선스

Copyright (C) 2026 Cruxbit Labs. **GNU Affero General Public License 버전 3 이상**(`AGPL-3.0-or-later`)에 따른 자유 소프트웨어입니다. 전문은 [LICENSE](LICENSE)에 있습니다.

- **무료로 사용할 수 있습니다.** 오픈이든 클로즈드든 어떤 프로젝트에서도 사용할 수 있습니다. agent-bridge로 코드를 빌드하고 테스트해도 프로젝트의 라이선스는 바뀌지 않습니다.
- **공유한 변경 사항은 공개 상태로 유지됩니다:** 수정한 agent-bridge를 배포하거나 네트워크를 통해 다른 사람이 사용하게 하는 경우, 그 전체 소스를 같은 라이선스로 그들이 이용할 수 있게 해야 합니다.
- 보증은 없습니다(라이선스 제15조 및 제16조).
