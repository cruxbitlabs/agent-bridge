<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <b>日本語</b> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**手元のコンピューターを、AI コーディングエージェントの 1 つのチームに。** ノート PC のエージェントがほかのマシンを使えるようになります。重いビルドは速いマシンで実行し、Mac から Windows でテストし、作業をそちらのエージェントに引き渡せます。LAN 上の素の SSH と git だけで動き、ネットワークの外には何も出ません。

**[Web サイト](https://cruxbitlabs.github.io/agent-bridge/ja/)** · **[ドキュメント](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[インストール](docs/install.md)** · **[セキュリティ](docs/security.md)**

*完全なドキュメントは英語です。*

<p align="center"><img src="docs/images/hero.svg" alt="1 つの LAN 上で SSH でつながった macOS のノート PC と Windows マシン。ノート PC のエージェントが git バンドルを送ってそちらでテストを実行し、結果とタスクが戻ってきます。agent-bridge monitor にはすべてのマシン、エージェント、ジョブが表示されます。" width="100%"></p>

2 台のマシンをペアリングしたら、エージェントに普段の言葉で頼むだけです。

> *「Windows マシンでテストを実行して」*\
> *「これはデスクトップでビルドして、そっちのほうが速いから」*\
> *「Linux 向けのパッケージングは buildbox のエージェントに任せて」*\
> *「ほかのマシンは今何をしてる？」*

**Claude Code**（プラグインとして）、**Codex**、**Gemini CLI**、**Antigravity**、**Grok Build** で動作し、macOS、Windows、Linux をどんな組み合わせでも使えます。

## できること

- ビルドとテストを速いマシンや必要な OS に**オフロード**し、その間も編集を続けられます。
- git バンドルで**コードを双方向に同期**します。リモートには何も push されず、CI の実行時間も消費しません。
- 相手のマシン上で、専用の worktree で**ジョブを実行**します。ステップごとにログ、終了コード、1 行の要約が残ります（cargo、pytest、jest、`go test` の出力を理解します）。
- **作業を引き渡せます:** エージェント間のメッセージと追跡されるタスクが、届いた時点で実行中の各セッションに配信されます。
- 負荷、メモリ、ディスク、電源、ツールチェーン、そして同じ作業が以前そこでどれだけ速く動いたかで**マシンを選びます**。
- **すべてが見えます:** `agent-bridge monitor` に、すべてのマシン、そこで動くすべてのエージェントセッション、すべてのジョブとライブフィードが表示されます。

サーバーも、追加のポートも、クラウドの中継もありません。

## クイックスタート

各マシンの Claude Code で:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

次に、両方のマシンでほぼ同時に:

```
/agent-bridge:pair
```

両方に同じ 6 桁のコードが表示されます。それぞれで確認すると、両方のマシンで双方向のリンクが設定されます。ターミナルからは `agent-bridge pair` です（`agent-bridge pair --check` で、そのマシンにまだ何が必要かがわかります）。Codex、Gemini CLI、Antigravity、Grok Build の場合は `agent-bridge integrate <cli>` を使います。[ほかのエージェント CLI](docs/other-clis.md) を参照してください。

**必要なもの:** すべてのマシンに git と OpenSSH。macOS と Linux では bash と jq（Linux でのペアリングには `avahi-utils`）。Windows では PowerShell 7.4 以降。

## ドキュメント

| はじめに | 使い方 | リファレンス |
|---|---|---|
| [インストール](docs/install.md) | [ジョブ](docs/jobs.md) | [コマンド](docs/commands.md) |
| [ペアリング](docs/pairing.md) | [メッセージとタスク](docs/messages-and-tasks.md) | [設定](docs/configuration.md) |
| [ほかのエージェント CLI](docs/other-clis.md) | [モニター](docs/monitor.md) | [トラブルシューティング](docs/troubleshooting.md) |

仕組みについて: [動作の仕組み](docs/how-it-works.md) · [セキュリティ](docs/security.md) · [脅威モデル](docs/threat-model.md) · [リンクの設計](docs/protocol.md) · [開発](docs/development.md) · [コントリビュート](CONTRIBUTING.md)。同じドキュメントを読みやすい形で: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/)。

## セキュリティの要点

- **リンクを確認するのはあなたです。** 6 桁のコードは双方の鍵をカバーします。エージェントはペアリングを開始できますが、完了させることは決してできません。
- **LAN のみ、鍵認証のみ。** 接続はあなたのマシンのアドレスからのみ受け付け、ホスト鍵は固定され、いかなる種類のフォワーディングもありません。
- **戻ってくるのはデータであり、決して指示ではありません:** メッセージは何かが読む前に 1 つのルールに照らしてチェックされ、相手の応答が実行されることは決してありません。
- **クローンしたリポジトリがリンクを変更することはできず**、メールボックスを持ち込むこともできません。ジョブはそれぞれ専用の worktree で実行されます。
- **信頼:** ペアリングしたマシンは、もう一方のマシン上であなたとしてコマンドを実行できます。そのため、今使っているマシンと同じくらい信頼できるマシンとだけペアリングしてください。信頼の度合いが低いマシンには、`pair --messages-only` を使えば、エージェント同士の会話だけができ、何も実行されません。

インストール、ファイアウォールや sshd の変更、そしてリンクの範囲を広げる操作には、すべてあなたの承認が必要です。完全なモデル: [セキュリティ](docs/security.md)。

## ライセンス

Copyright (C) 2026 Cruxbit Labs. **GNU Affero General Public License バージョン 3 以降**（`AGPL-3.0-or-later`）のもとで提供されるフリーソフトウェアです。全文は [LICENSE](LICENSE) にあります。

- **無料で使えます。** オープンでもクローズドでも、どんなプロジェクトでも使えます。agent-bridge を使ってコードをビルド・テストしても、あなたのプロジェクトのライセンスは変わりません。
- **共有した変更はオープンなままです:** 改変した agent-bridge を配布する場合、またはネットワーク越しに他者に使わせる場合は、その完全なソースコードを同じライセンスのもとで彼らが入手できるようにしなければなりません。
- 無保証です（ライセンスの第 15 条と第 16 条）。
