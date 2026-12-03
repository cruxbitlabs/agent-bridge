<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <b>Deutsch</b> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**Deine Rechner, als ein Team von KI-Coding-Agenten.** Lass den Agenten auf deinem Laptop deine anderen Maschinen nutzen:
schwere Builds auf der schnellen laufen lassen, vom Mac aus unter Windows testen und Arbeit an den Agenten dort übergeben. Einfach SSH und git
in deinem LAN; nichts verlässt dein Netzwerk.

**[Website](https://cruxbitlabs.github.io/agent-bridge/de/)** · **[Docs](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[Installation](docs/install.md)** · **[Sicherheit](docs/security.md)**

*Die vollständige Dokumentation ist auf Englisch.*

<p align="center"><img src="docs/images/hero.svg" alt="Ein macOS-Laptop und ein Windows-Rechner in einem LAN, per SSH verbunden: Der Agent des Laptops schickt ein git-Bundle und führt dort die Tests aus, Ergebnisse und Aufgaben kommen zurück, und agent-bridge monitor zeigt jede Maschine, jeden Agenten und jeden Job." width="100%"></p>

Sobald zwei Maschinen gekoppelt sind, frag deinen Agenten in deinen eigenen Worten:

> *„Führ die Tests auf dem Windows-Rechner aus.“*\
> *„Bau das auf dem Desktop, der ist schneller.“*\
> *„Gib das Linux-Packaging an den Agenten auf buildbox ab.“*\
> *„Was machen die anderen Maschinen gerade?“*

Funktioniert mit **Claude Code** (als Plugin), **Codex**, **Gemini CLI**, **Antigravity** und **Grok Build**, auf macOS,
Windows und Linux in jeder Kombination.

## Was es macht

- **Builds und Tests auslagern** auf die schnellere Maschine oder auf das Betriebssystem, das du brauchst, während du weiter editierst.
- **Code synchronisieren** in beide Richtungen als git-Bundles: Nichts wird auf ein Remote gepusht, und keine CI-Minuten werden verbraucht.
- **Jobs ausführen** in einem eigenen Worktree auf der anderen Maschine, mit Log, Exit-Code und einer einzeiligen Zusammenfassung pro Schritt
  (cargo, pytest, jest und `go test` werden verstanden).
- **Arbeit übergeben:** Nachrichten und verfolgte Aufgaben zwischen Agenten, zugestellt in jede laufende Sitzung, sobald sie ankommen.
- **Die Maschine wählen** nach Last, Speicher, Festplatte, Stromversorgung, Toolchains und danach, wie schnell dieselbe Arbeit dort zuvor lief.
- **Alles sehen:** `agent-bridge monitor` zeigt jede Maschine, jede Agenten-Sitzung darauf, jeden Job und einen Live-Feed.

Kein Server, kein zusätzlicher Port, kein Cloud-Relay.

## Schnellstart

Auf jeder Maschine, in Claude Code:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Dann auf beiden Maschinen ungefähr gleichzeitig:

```
/agent-bridge:pair
```

Beide zeigen denselben 6-stelligen Code. Bestätige ihn auf beiden, und die Verbindung ist auf beiden eingerichtet, in beide Richtungen. Im
Terminal ist es `agent-bridge pair` (und `agent-bridge pair --check` sagt, was einer Maschine noch fehlt). Für Codex,
Gemini CLI, Antigravity oder Grok Build: `agent-bridge integrate <cli>`, siehe [Andere Agenten-CLIs](docs/other-clis.md).

**Voraussetzungen:** git und OpenSSH überall; bash und jq auf macOS und Linux (`avahi-utils` auf Linux fürs Koppeln);
PowerShell 7.4+ auf Windows.

## Dokumentation

| Erste Schritte | Verwendung | Referenz |
|---|---|---|
| [Installation](docs/install.md) | [Jobs](docs/jobs.md) | [Befehle](docs/commands.md) |
| [Koppeln](docs/pairing.md) | [Nachrichten und Aufgaben](docs/messages-and-tasks.md) | [Konfiguration](docs/configuration.md) |
| [Andere Agenten-CLIs](docs/other-clis.md) | [Monitor](docs/monitor.md) | [Fehlerbehebung](docs/troubleshooting.md) |

Wie es gebaut ist: [So funktioniert es](docs/how-it-works.md) · [Sicherheit](docs/security.md) ·
[Bedrohungsmodell](docs/threat-model.md) · [Das Design der Verbindung](docs/protocol.md) · [Entwicklung](docs/development.md) ·
[Mitwirken](CONTRIBUTING.md).
Dieselbe Doku, leichter zu lesen: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## Sicherheit in Kürze

- **Du bestätigst die Verbindung.** Der 6-stellige Code deckt die Schlüssel beider Seiten ab; ein Agent kann ein Koppeln starten, aber nie
  abschließen.
- **Nur LAN und nur Schlüssel,** nur von den Adressen deiner Maschine, Host-Schlüssel fest hinterlegt, keinerlei Weiterleitung.
- **Was zurückkommt, sind Daten, nie Anweisungen:** Eine Nachricht wird gegen eine Regel geprüft, bevor irgendetwas sie liest,
  und die Antwort eines Peers wird nie ausgeführt.
- **Ein geklontes Repository kann die Verbindung nicht ändern** und kein Postfach mitbringen; Jobs laufen in eigenen Worktrees.
- **Vertrauen:** Eine Maschine, die du koppelst, kann auf der anderen Befehle als du ausführen, also kopple nur Maschinen, denen du so sehr
  vertraust wie der, an der du sitzt. Für eine, der du weniger vertraust, lässt `pair --messages-only` ihre Agenten reden und nichts ausführen.

Installationen, Änderungen an Firewall oder sshd und jede Erweiterung der Verbindung brauchen dein OK. Das vollständige Modell: [Sicherheit](docs/security.md).

## Lizenz

Copyright (C) 2026 Cruxbit Labs. Freie Software unter der **GNU Affero General Public License, Version 3 oder neuer**
(`AGPL-3.0-or-later`); der Text steht in [LICENSE](LICENSE).

- **Die Nutzung ist frei,** in jedem Projekt, offen oder geschlossen. agent-bridge zum Bauen und Testen deines Codes zu nutzen, ändert
  die Lizenz deines Projekts nicht.
- **Änderungen, die du teilst, bleiben offen:** Wenn du ein verändertes agent-bridge verbreitest oder andere es über ein Netzwerk nutzen lässt,
  muss ihnen der vollständige Quellcode unter derselben Lizenz zur Verfügung stehen.
- Keine Gewährleistung (Abschnitte 15 und 16 der Lizenz).
