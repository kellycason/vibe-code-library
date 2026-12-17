---
name: access-to-power-platform
description: "Inventory, assess, plan, refactor, migrate, and document Microsoft Access databases (.accdb/.mdb) into modern Microsoft Power Platform solutions (Dataverse, Model-Driven Apps, Canvas Apps, Code Apps, Power Pages, Power Automate, reporting). Use when a user uploads or points to an Access database or folder of databases, asks to reverse-engineer an unknown Access schema/VBA/forms/queries, triage a portfolio of Access DBs, choose the right Power Platform app architecture, migrate schema and data to Dataverse, or generate solution documentation."
argument-hint: "Path to .accdb/.mdb file or folder, plus goal (triage, assess, plan, build, document)"
user-invocable: true
disable-model-invocation: false
---

# Access to Power Platform Migration

Deterministic extraction + structured migration contract + right-sized Power Platform rebuilds. Never guess schema or business logic from filenames alone, and never mutate the customer's original database file.

## Output Discipline (Anti-Slop Rules)

- Produce **only** artifacts that directly drive a customer decision, build step, or operational handoff.
- Separate **Facts** (extracted from DB), **Inferences** (AI-proposed Choices, keys, rules, dead objects), and **Decisions** (customer-approved).
- Keep summaries short and scannable (tables and bullets, not essays). Never pad documentation with generic Power Platform marketing prose.
- Never silently drop objects, truncate values, or assume data integrity—flag anomalies explicitly.

## Workflow Phases

Run phases sequentially; stop for explicit user confirmation between **Assess → Plan** and **Plan → Build/Deploy**.

### Phase 0 — Portfolio Triage (Folders of multiple DBs)

When given a folder with multiple `.accdb`/`.mdb`/`.accde` files, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.copilot\skills\access-to-power-platform\scripts\triage-portfolio.ps1" -FolderPath "<folder>" -OutDir ".\triage"
```

Surface:
- Exact/near clones (matching `schemaFingerprint`) and shared linked-table backends (split FE/BE).
- Compiled/locked files (`.accde`/`.mde` — VBA/UI source unavailable).
- Complexity tiers (`Data-Only`, `Simple`, `Moderate`, `Complex`) and Retire / Consolidate / Rebuild recommendations.

### Phase 1 — Deterministic Extraction & Assessment (Single DB)

Run the extractor on a single `.accdb`/`.mdb` (copies source safely; never mutates original; disables macros/VBA):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.copilot\skills\access-to-power-platform\scripts\extract-access.ps1" -DbPath "<path-to-db>" -OutDir ".\assessment"
```

Outputs in `$OutDir`:
- `inventory.json` — tables, fields, indexes, relations, queries, containers, linked sources, startup props, Dataverse compatibility flags, Choice candidates, alternate-key candidates, self-references, junction classifications, and data-profile metrics.
- `source\` — `SaveAsText` exports of forms, reports, macros, modules, queries, and table Data Macros (when present).
- `reachability.json` — entry points (`AutoExec`, `StartUpForm`), unreferenced-object quarantine list, and dynamic-code flags (`Eval`, dynamic `OpenForm`, `Environ`, `Shell`, `CreateObject`, string-built SQL).

**Always run targeted data-integrity checks** when fields imply business invariants (e.g., `AvailableCopies` vs open `Loans`, status vs dates, primary-flag uniqueness, orphan rows) and report concrete drift.

### Phase 2 — Recommend Architecture & Build Migration Contract

Read [`references/decision-and-mapping.md`](./references/decision-and-mapping.md) before recommending targets or writing the contract.

1. **Solutioning & Dataverse Modeling Gate (Required — never silently invent defaults):**
   - Query existing publishers in the target environment when connected; ask the user to confirm:
     - **Solution Display Name & Unique Name** (new or existing unmanaged solution)
     - **Publisher & Prefix** (reuse existing publisher + its `customizationoptionvalueprefix`, or create new 2–8 char prefix)
     - **Table Modeling Strategy (Hybrid Create + Reuse):** explicitly review which Access tables map to **existing Dataverse/CDM tables** (`contact`, `account`, `incident`, etc. — mapping standard columns via `references/cdm-mappings.json` and adding only custom extension columns + `*_legacyid`) vs **new custom tables**
     - **Ownership & Security/RBAC** (`Organization` vs `User/Team` + roles)
2. **Help the customer choose the target app type** using the App-Type Decision Matrix in `references/decision-and-mapping.md` — recommend a primary option backed by observed facts from `inventory.json`, and explain alternatives in 1 line each when tradeoffs exist.
3. **Resolve legacy unknowns & classify automation (`automationPlan[]`):**
   - Translate active queries, macros, Data Macros, and VBA into plain-English business rules for customer sign-off.
   - Classify each active Macro, Data Macro, Action Query, and VBA routine into `automationPlan[]` by behavior (never 1:1 macro → flow): `power_automate_flow` (emails, approvals, schedules, external calls), `business_rule` / `formula_column` (validation, defaults, show/hide), `dataverse_plugin` (synchronous atomic math), `app_navigation` (`AutoExec`/`OpenForm` replaced by SiteMap), or `retire` (confirmed dead objects). Never auto-delete objects flagged with dynamic VBA references.
   - Normalize flat/repeating-column Access anti-patterns (`Item1`/`Item2`) and confirm Choice conversions, Alternate Keys, reporting target, and data-drift fixes.
4. **Generate `migration-contract.json`** deterministically from `inventory.json` + approved decisions (pass `-ReuseTables @("Patrons=contact")` for CDM reuse and `-AutomationPlanPath ".\automation-plan.json"` for approved automation specs):

```powershell
& "$HOME\.copilot\skills\access-to-power-platform\scripts\generate-contract.ps1" -InventoryPath ".\assessment\inventory.json" -OutPath ".\migration-contract.json" -SolutionName "<UniqueName>" -SolutionDisplayName "<Display Name>" -PublisherPrefix "<prefix>" -PrimaryAppTarget "<target>" -ConvertChoices @("Table.Field") -ReuseTables @("SourceTable=contact") [-AutomationPlanPath ".\automation-plan.json"]
```

### Phase 3 — Build, Deploy & Migrate Data

All deployment and migration scripts consume `migration-contract.json` as the single source of truth. Always run `-DryRun` first and confirm target environment URL before live writes.

1. **Deploy Dataverse schema** (Solution, Global Choices, Tables, Columns, Relationships, Alternate Keys):

```powershell
& "$HOME\.copilot\skills\access-to-power-platform\scripts\deploy-dataverse-schema.ps1" -ContractPath ".\migration-contract.json" -EnvironmentUrl "https://<org>.crm.dynamics.com" -ReceiptOutPath ".\deploy-receipt.json" [-DryRun]
```

2. **Export Access data to JSON** (preserves multiline text, quotes, HTML, Decimal scale, DateOnly/Date+Time; maps Choice raw values; extracts OLE binaries to `blobs\`):

```powershell
& "$HOME\.copilot\skills\access-to-power-platform\scripts\export-access-data.ps1" -DbPath "<path-to-db>" -ContractPath ".\migration-contract.json" -OutDir ".\migration-data"
```

3. **Run idempotent 2-pass data load & row-count verification** (upserts via `*_legacyid` Alternate Key; Pass 1 topological order, Pass 2 self-referencing lookups):

```powershell
& "$HOME\.copilot\skills\access-to-power-platform\scripts\migrate-dataverse-data.ps1" -ContractPath ".\migration-contract.json" -ExportDir ".\migration-data" -DeployReceiptPath ".\deploy-receipt.json" -EnvironmentUrl "https://<org>.crm.dynamics.com" -VerifyOutPath ".\verify-migration.json" [-DryRun]
```

4. **Build App UX & Automation** from `migration-contract.json`:
   - **Model-Driven App (built-in deterministic script):**
     ```powershell
     & "$HOME\.copilot\skills\access-to-power-platform\scripts\deploy-model-driven-app.ps1" -ContractPath ".\migration-contract.json" -EnvironmentUrl "https://<org>.crm.dynamics.com" -AppReceiptOutPath ".\app-receipt.json"
     ```
   - **Other App UX:** `genpage` (Generative Pages), `canvas-app` (Canvas), `power-platform-code-apps` / `create-code-app` (Code App), or `power-pages-code-site` / `create-site` (external portal).
   - **Automation & logic (from `automationPlan[]`):**
     - **Ordering & preflight rule:** Always deploy Dataverse schema (Step 1) **before** creating flows—the Flow API validates `entityName` and Global Choice integer values live at save time. Always run `preflight_flow` first and set `connectionReferences.<key>.source = "Embedded"` (never `"Invoker"`).
     - For each item where `targetType == "power_automate_flow"` and `status == "approved"`, invoke the **`create-flow`** / **`build-flow`** skill (using `flowagent` MCP) with the item's trigger, target Dataverse tables, exact Choice integer values from `targetModel.globalChoices`, connectors, and plain-English action steps, targeting the same environment and solution (`decisions.solutionName`), then update its `status` to `"built"`.
     - For `business_rule` / `formula_column` / `dataverse_plugin` items, implement synchronously in Dataverse rather than converting to async flows.
     - Skip `app_navigation` (handled natively by the app) and `retire` items.

### Phase 4 — Verify & Generate Living Documentation

1. Review `verify-migration.json` (100% row-count parity, 0 load errors, 0 broken lookups) and validate converted Choices, precision, dates, security roles, and core user tasks.
2. **Generate concise post-build documentation** from the contract + deployed receipt + verification results:

```powershell
& "$HOME\.copilot\skills\access-to-power-platform\scripts\generate-docs.ps1" -ContractPath ".\migration-contract.json" -DeployReceiptPath ".\deploy-receipt.json" -VerifyPath ".\verify-migration.json" -ReachabilityPath ".\assessment\reachability.json" -OutPath ".\solution-documentation.md"
```
