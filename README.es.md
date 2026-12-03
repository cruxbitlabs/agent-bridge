<p align="right"><a href="README.md">English</a> · <b>Español</b> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**Tus computadoras, trabajando como un solo equipo de agentes de programación con IA.** Deja que el agente de tu laptop use tus otras máquinas:
ejecuta las compilaciones pesadas en la rápida, prueba en Windows desde una Mac y pásale trabajo al agente de allá. Solo SSH y git
en tu LAN; nada sale de tu red.

**[Sitio web](https://cruxbitlabs.github.io/agent-bridge/es/)** · **[Documentación](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[Instalación](docs/install.md)** · **[Seguridad](docs/security.md)**

*La documentación completa está en inglés.*

<p align="center"><img src="docs/images/hero.svg" alt="Una laptop macOS y una máquina Windows en la misma LAN, conectadas por SSH: el agente de la laptop envía un git bundle y ejecuta las pruebas allá, vuelven los resultados y las tareas, y agent-bridge monitor muestra cada máquina, agente y trabajo." width="100%"></p>

Una vez que dos máquinas están emparejadas, pídele a tu agente con tus propias palabras:

> *"Corre las pruebas en la máquina Windows."*\
> *"Compila esto en el escritorio, es más rápido."*\
> *"Pásale el empaquetado de Linux al agente de buildbox."*\
> *"¿Qué están haciendo las otras máquinas?"*

Funciona con **Claude Code** (como plugin), **Codex**, **Gemini CLI**, **Antigravity** y **Grok Build**, en macOS,
Windows y Linux en cualquier combinación.

## Qué hace

- **Delega** compilaciones y pruebas a la máquina más rápida, o al sistema operativo que necesitas, mientras sigues editando.
- **Sincroniza el código** en ambos sentidos como git bundles: no se hace push a ningún remoto y no se gastan minutos de CI.
- **Ejecuta trabajos** en su propio worktree en la otra máquina, con un log, un código de salida y un resumen de una línea por paso
  (entiende cargo, pytest, jest y `go test`).
- **Pasa trabajo:** mensajes y tareas con seguimiento entre agentes, entregados a cada sesión en curso a medida que llegan.
- **Elige la máquina** según carga, memoria, disco, energía, toolchains y qué tan rápido corrió ahí el mismo trabajo antes.
- **Míralo todo:** `agent-bridge monitor` muestra cada máquina, cada sesión de agente en ella, cada trabajo y un feed en vivo.

Sin servidor, sin puerto extra, sin relay en la nube.

## Inicio rápido

En cada máquina, en Claude Code:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Luego, en ambas máquinas más o menos al mismo tiempo:

```
/agent-bridge:pair
```

Ambas muestran el mismo código de 6 dígitos. Confírmalo en cada una y el enlace queda configurado en las dos, en ambos sentidos. Desde una
terminal es `agent-bridge pair` (y `agent-bridge pair --check` dice qué le falta todavía a una máquina). Para Codex,
Gemini CLI, Antigravity o Grok Build: `agent-bridge integrate <cli>`, consulta [Otras CLI de agentes](docs/other-clis.md).

**Requisitos:** git y OpenSSH en todas; bash y jq en macOS y Linux (`avahi-utils` en Linux para el emparejamiento);
PowerShell 7.4+ en Windows.

## Documentación

| Primeros pasos | Uso | Referencia |
|---|---|---|
| [Instalación](docs/install.md) | [Trabajos](docs/jobs.md) | [Comandos](docs/commands.md) |
| [Emparejamiento](docs/pairing.md) | [Mensajes y tareas](docs/messages-and-tasks.md) | [Configuración](docs/configuration.md) |
| [Otras CLI de agentes](docs/other-clis.md) | [Monitor](docs/monitor.md) | [Solución de problemas](docs/troubleshooting.md) |

Cómo está hecho: [Cómo funciona](docs/how-it-works.md) · [Seguridad](docs/security.md) ·
[Modelo de amenazas](docs/threat-model.md) · [El diseño del enlace](docs/protocol.md) · [Desarrollo](docs/development.md) · [Cómo contribuir](CONTRIBUTING.md).
La misma documentación, más fácil de leer: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## Seguridad en resumen

- **Tú confirmas el enlace.** El código de 6 dígitos cubre las claves de ambos lados; un agente puede iniciar un emparejamiento pero nunca terminar
  uno.
- **Solo LAN y solo con claves,** únicamente desde las direcciones de tu máquina, claves de host fijadas, sin reenvío de ningún tipo.
- **Lo que vuelve son datos, nunca instrucciones:** un mensaje se valida contra una regla antes de que nada lo lea,
  y la respuesta de un par nunca se ejecuta.
- **Un repositorio clonado no puede cambiar el enlace** ni traer un buzón consigo; los trabajos corren en worktrees propios.
- **Confianza:** una máquina que emparejas puede ejecutar comandos como tú en la otra, así que empareja solo máquinas en las que confíes tanto como
  en la que estás usando. Para una en la que confías menos, `pair --messages-only` deja que sus agentes hablen y no ejecuten nada.

Las instalaciones, los cambios de firewall o de sshd y cualquier ampliación del enlace necesitan tu aprobación. El modelo completo: [Seguridad](docs/security.md).

## Licencia

Copyright (C) 2026 Cruxbit Labs. Software libre bajo la **GNU Affero General Public License, versión 3 o posterior**
(`AGPL-3.0-or-later`); el texto está en [LICENSE](LICENSE).

- **Usarlo es gratis,** en cualquier proyecto, abierto o cerrado. Usar agent-bridge para compilar y probar tu código no cambia
  la licencia de tu proyecto.
- **Los cambios que compartes siguen abiertos:** si distribuyes un agent-bridge modificado, o dejas que otros usen uno a través de una red,
  su código fuente completo debe estar disponible para ellos bajo la misma licencia.
- Sin garantía (secciones 15 y 16 de la licencia).
