<p align="right"><a href="README.md">English</a> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <b>Français</b> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**Vos ordinateurs, réunis en une seule équipe d'agents de code IA.** Laissez l'agent de votre portable utiliser vos autres machines :
lancez les gros builds sur la plus rapide, testez sous Windows depuis un Mac et confiez du travail à l'agent qui s'y trouve. Du simple SSH et git
sur votre LAN ; rien ne quitte votre réseau.

**[Site web](https://cruxbitlabs.github.io/agent-bridge/fr/)** · **[Docs](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[Installation](docs/install.md)** · **[Sécurité](docs/security.md)**

*La documentation complète est en anglais.*

<p align="center"><img src="docs/images/hero.svg" alt="Un portable macOS et une machine Windows sur un même LAN, reliés par SSH : l'agent du portable envoie un bundle git et y lance les tests, les résultats et les tâches reviennent, et agent-bridge monitor affiche chaque machine, chaque agent et chaque job." width="100%"></p>

Une fois deux machines appairées, demandez à votre agent avec vos propres mots :

> *« Lance les tests sur la machine Windows. »*\
> *« Compile ça sur le PC fixe, c'est plus rapide. »*\
> *« Confie le packaging Linux à l'agent sur buildbox. »*\
> *« Qu'est-ce que font les autres machines ? »*

Fonctionne avec **Claude Code** (en tant que plugin), **Codex**, **Gemini CLI**, **Antigravity** et **Grok Build**, sur macOS,
Windows et Linux, dans n'importe quelle combinaison.

## Ce que ça fait

- **Déléguez** les builds et les tests à la machine la plus rapide, ou à l'OS dont vous avez besoin, pendant que vous continuez à éditer.
- **Synchronisez le code** dans les deux sens sous forme de bundles git : rien n'est poussé vers un dépôt distant, et aucune minute de CI n'est consommée.
- **Lancez des jobs** dans leur propre worktree sur l'autre machine, avec un journal, un code de sortie et un résumé d'une ligne par étape
  (cargo, pytest, jest et `go test` sont pris en charge).
- **Passez le relais :** messages et tâches suivies entre agents, remis dans chaque session en cours dès leur arrivée.
- **Choisissez la machine** selon la charge, la mémoire, le disque, l'alimentation, les toolchains et la vitesse à laquelle le même travail s'y est exécuté auparavant.
- **Voyez tout :** `agent-bridge monitor` affiche chaque machine, chaque session d'agent qui y tourne, chaque job et un flux en direct.

Pas de serveur, pas de port supplémentaire, pas de relais dans le cloud.

## Démarrage rapide

Sur chaque machine, dans Claude Code :

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Puis sur les deux machines, à peu près en même temps :

```
/agent-bridge:pair
```

Les deux affichent le même code à 6 chiffres. Confirmez-le sur chacune, et la liaison est établie sur les deux, dans les deux sens. Depuis un
terminal, c'est `agent-bridge pair` (et `agent-bridge pair --check` indique ce qu'il manque encore à une machine). Pour Codex,
Gemini CLI, Antigravity ou Grok Build : `agent-bridge integrate <cli>`, voir [Autres CLI d'agents](docs/other-clis.md).

**Prérequis :** git et OpenSSH partout ; bash et jq sur macOS et Linux (`avahi-utils` sur Linux pour l'appairage) ;
PowerShell 7.4+ sur Windows.

## Documentation

| Premiers pas | Utilisation | Référence |
|---|---|---|
| [Installation](docs/install.md) | [Jobs](docs/jobs.md) | [Commandes](docs/commands.md) |
| [Appairage](docs/pairing.md) | [Messages et tâches](docs/messages-and-tasks.md) | [Configuration](docs/configuration.md) |
| [Autres CLI d'agents](docs/other-clis.md) | [Monitor](docs/monitor.md) | [Dépannage](docs/troubleshooting.md) |

Comment c'est construit : [Fonctionnement](docs/how-it-works.md) · [Sécurité](docs/security.md) ·
[Modèle de menaces](docs/threat-model.md) · [La conception de la liaison](docs/protocol.md) · [Développement](docs/development.md) ·
[Contribuer](CONTRIBUTING.md).
La même documentation, plus agréable à lire : [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## La sécurité en bref

- **C'est vous qui confirmez la liaison.** Le code à 6 chiffres couvre les clés des deux côtés ; un agent peut lancer un appairage mais jamais
  le terminer.
- **LAN uniquement et clés uniquement,** depuis les adresses de votre machine uniquement, clés d'hôte épinglées, aucune redirection d'aucune sorte.
- **Ce qui revient, ce sont des données, jamais des instructions :** un message est vérifié selon une règle avant que quoi que ce soit ne le lise,
  et la réponse d'un pair n'est jamais exécutée.
- **Un dépôt cloné ne peut pas modifier la liaison** ni apporter une boîte aux lettres avec lui ; les jobs s'exécutent dans leurs propres worktrees.
- **Confiance :** une machine que vous appairez peut exécuter des commandes sous votre identité sur l'autre ; n'appairez donc que des machines
  auxquelles vous faites autant confiance qu'à celle devant laquelle vous êtes. Pour une machine en laquelle vous avez moins confiance,
  `pair --messages-only` permet à ses agents de communiquer sans rien exécuter.

Les installations, les modifications du pare-feu ou de sshd et tout élargissement de la liaison nécessitent votre accord. Le modèle complet : [Sécurité](docs/security.md).

## Licence

Copyright (C) 2026 Cruxbit Labs. Logiciel libre sous la **GNU Affero General Public License, version 3 ou ultérieure**
(`AGPL-3.0-or-later`) ; le texte se trouve dans [LICENSE](LICENSE).

- **L'utilisation est libre,** dans tout projet, ouvert ou fermé. Utiliser agent-bridge pour compiler et tester votre code ne change pas
  la licence de votre projet.
- **Les modifications que vous partagez restent ouvertes :** si vous distribuez un agent-bridge modifié, ou permettez à d'autres d'en utiliser un
  via un réseau, son code source complet doit leur être accessible sous la même licence.
- Aucune garantie (sections 15 et 16 de la licence).
