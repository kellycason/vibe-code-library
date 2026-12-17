# Power Platform Vibe Code Library

A plugin marketplace for AI-assisted (&ldquo;vibe&rdquo;) coding on the
Microsoft Power Platform. Each plugin bundles agent skills that teach a coding
agent how to build, secure, deploy, and validate real solutions.

**Landing page:** https://kellycason.github.io/vibe-code-library/

Looking for reference guides and one-pagers instead? See the
[Power Platform Docs](https://kellycason.github.io/docs/).

## Install as plugins

Add the marketplace once, then install any plugin:

```text
/plugin marketplace add kellycason/vibe-code-library
/plugin install copilot-studio@vibe-code-library
/plugin install power-pages@vibe-code-library
/plugin install code-apps@vibe-code-library
/plugin install access-migration@vibe-code-library
```

## Plugins

| Plugin | Skill | Browse | Manual ZIP |
| --- | --- | --- | --- |
| `copilot-studio` | Copilot Studio Agent Engineering | [Open](plugins/copilot-studio/skills/copilot-studio-agent-engineering/) | [ZIP](https://github.com/kellycason/vibe-code-library/releases/latest/download/copilot-studio-agent-engineering.zip) |
| `power-pages` | Power Pages Code Site | [Open](plugins/power-pages/skills/power-pages-code-site/) | [ZIP](https://github.com/kellycason/vibe-code-library/releases/latest/download/power-pages-code-site.zip) |
| `code-apps` | Power Platform Code Apps | [Open](plugins/code-apps/skills/power-platform-code-apps/) | [ZIP](https://github.com/kellycason/vibe-code-library/releases/latest/download/power-platform-code-apps.zip) |
| `access-migration` | Access to Power Platform | [Open](plugins/access-migration/skills/access-to-power-platform/) | [ZIP](https://github.com/kellycason/vibe-code-library/releases/latest/download/access-to-power-platform.zip) |

## copilot-studio

Helps coding agents preserve YAML identities, ground answers in actual source
material, audit trigger and dialog behavior, wire conversational files to Power
Automate safely, verify transactions and custom channels, and distinguish
authoring success from runtime correctness.

Short link: https://kellycason.github.io/vibe-code-library/#copilot-studio-agent-engineering

```text
/plugin install copilot-studio@vibe-code-library
```

Prefer a manual install? Unzip the ZIP into
`.github/skills/copilot-studio-agent-engineering/` for one workspace or
`~/.copilot/skills/copilot-studio-agent-engineering/` globally. See the
[skill README](plugins/copilot-studio/skills/copilot-studio-agent-engineering/README.md)
for installers, version pinning, updates, and example prompts.

## power-pages

Helps coding agents build, secure, deploy, debug, and validate React/Vite Power
Pages SPA code sites, including Dataverse, Server Logic, and SharePoint document
management.

Short link: https://kellycason.github.io/vibe-code-library/#power-pages-code-site

```text
/plugin install power-pages@vibe-code-library
```

Prefer a manual install? Unzip the ZIP into
`.github/skills/power-pages-code-site/` for one workspace or
`~/.copilot/skills/power-pages-code-site/` globally. See the
[skill README](plugins/power-pages/skills/power-pages-code-site/README.md) for
installers, version pinning, updates, and example prompts.

## code-apps

Helps coding agents scaffold, authenticate, connect, deploy, debug, and validate
React/Vite Power Apps code apps hosted on Power Platform. It covers Dataverse,
generated TypeScript services, file columns, connectors, Copilot Studio,
GCC/sovereign targeting, and ALM.

Short link: https://kellycason.github.io/vibe-code-library/#power-platform-code-apps

```text
/plugin install code-apps@vibe-code-library
```

Prefer a manual install? Unzip the ZIP into
`.github/skills/power-platform-code-apps/` for one workspace or
`~/.copilot/skills/power-platform-code-apps/` globally. See the
[skill README](plugins/code-apps/skills/power-platform-code-apps/README.md) for
installers, version pinning, updates, and example prompts.

## access-migration

Helps coding agents triage, extract, assess, plan, migrate, and document
Microsoft Access databases (`.accdb`/`.mdb`) into Power Platform solutions
using deterministic PowerShell scripts, a canonical `migration-contract.json`,
hybrid CDM/Dataverse modeling, 2-pass idempotent data migration, and
Model-Driven App deployment.

Short link: https://kellycason.github.io/vibe-code-library/#access-to-power-platform

```text
/plugin install access-migration@vibe-code-library
```

Prefer a manual install? Unzip the ZIP into
`.github/skills/access-to-power-platform/` for one workspace or
`~/.copilot/skills/access-to-power-platform/` globally. See the
[skill README](plugins/access-migration/skills/access-to-power-platform/README.md)
for installers, version pinning, updates, and example prompts.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Reusable guidance must be grounded in
first-party documentation or reproduced evidence and must not include tenant,
customer, credential, identity, environment, or record-specific data.

Licensed under the [MIT License](LICENSE).
