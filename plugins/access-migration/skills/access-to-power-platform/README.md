# Access to Power Platform Agent Skill

Reusable guidance and deterministic PowerShell scripts for inventorying,
assessing, planning, migrating, and documenting Microsoft Access databases
(`.accdb`/`.mdb`) into Microsoft Power Platform solutions.

Current version: **1.0.0**

## What It Covers

- Portfolio triage across folders of `.accdb`/`.mdb`/`.accde` files (clone
  detection, split FE/BE identification, complexity tiers)
- Safe, read-only single-database extraction (`inventory.json`, `SaveAsText`
  source exports, and reachability/quarantine analysis)
- App-type selection across Model-Driven Apps, Generative/Custom Pages, Canvas
  Apps, Code Apps, Power Pages, and reporting
- Hybrid Dataverse modeling (reusing CDM tables like `contact`, `account`, and
  `incident` alongside custom tables)
- Automation classification for macros, Data Macros, action queries, and VBA
  (Power Automate flows, Business Rules, Formula Columns, plug-ins, or retire)
- Canonical `migration-contract.json` generation as a single source of truth
- Deterministic Dataverse schema deployment, JSON data export, idempotent
  2-pass data migration with row-count verification, and Model-Driven App
  deployment
- Post-build solution documentation generated from contract and deployment
  receipts

## Package Contents

- `SKILL.md` - phased workflow, confirmation gates, and script invocation rules.
- `references/decision-and-mapping.md` - App-Type Decision Matrix,
  Access-to-Dataverse type mapping, and canonical `migration-contract.json`
  schema.
- `references/cdm-mappings.json` - standard field-mapping patterns for reusing
  Dataverse CDM tables (`contact`, `account`, `incident`).
- `references/fluent-svg-icons.json` - Fluent-style SVG table icons used during
  Model-Driven App deployment.
- `scripts/` - deterministic PowerShell scripts for triage, extraction,
  contract generation, schema deployment, data export/migration, Model-Driven
  App deployment, and documentation generation.
- `VERSION` - current semantic version.
- `CHANGELOG.md` - release history.

## Install In One Workspace

Download the latest
[`access-to-power-platform.zip`](https://github.com/kellycason/vibe-code-library/releases/latest/download/access-to-power-platform.zip),
extract it, and place the complete folder here:

```text
<workspace>/.github/skills/access-to-power-platform/
```

The resulting path must be:

```text
<workspace>/.github/skills/access-to-power-platform/SKILL.md
```

## Install Globally

Place the complete folder at:

```text
~/.copilot/skills/access-to-power-platform/
```

## Install Or Update With A Script

On Windows:

```powershell
Invoke-WebRequest `
  https://raw.githubusercontent.com/kellycason/vibe-code-library/main/scripts/install-skill.ps1 `
  -OutFile install-power-platform-skill.ps1

.\install-power-platform-skill.ps1 `
  -Skill access-to-power-platform `
  -Scope Workspace

Remove-Item .\install-power-platform-skill.ps1
```

For a global installation, use `-Scope Global`. Add `-Force` to update an
existing installation. Pin a release with:

```powershell
-Version access-to-power-platform-v1.0.0
```

On macOS or Linux:

```bash
curl -fsSLO https://raw.githubusercontent.com/kellycason/vibe-code-library/main/scripts/install-skill.sh
chmod +x install-skill.sh
./install-skill.sh --skill access-to-power-platform --scope workspace
rm install-skill.sh
```

Use `--scope global`, `--force`, or
`--version access-to-power-platform-v1.0.0` as needed.

## Use

Ensure **Chat: Use Agent Skills** (`chat.agent.skills`) is enabled in VS Code,
then ask naturally, for example:

- "Triage the Access databases in this folder and recommend what to retire,
  consolidate, or rebuild."
- "Extract and assess `inventory.accdb` without modifying the file."
- "Recommend the right Power Platform architecture and generate a migration
  contract for this Access database."
- "Deploy the Dataverse schema and run a dry-run data migration from
  `migration-contract.json`."
- "Generate post-build solution documentation from the deployment and
  verification receipts."

Copilot can discover the skill automatically, or invoke
`/access-to-power-platform` explicitly.

## Other Agent Locations

The same package can be copied to:

- `.agents/skills/access-to-power-platform/`
- `.claude/skills/access-to-power-platform/`
- `~/.agents/skills/access-to-power-platform/`
- `~/.claude/skills/access-to-power-platform/`

## Evidence And Privacy

Extraction scripts copy the source database before reading and never mutate the
original file. The skill separates extracted facts, AI-proposed inferences, and
user-approved decisions, and contains no tenant, customer, user, environment, or
record identifiers.

The copy in this repository is canonical. Improve it here, run the validator,
record the change in `CHANGELOG.md`, and publish a matching semantic-version tag.
