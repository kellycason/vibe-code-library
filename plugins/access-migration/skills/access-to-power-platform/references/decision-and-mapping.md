# Access → Power Platform Decision & Mapping Reference

## 1. App-Type Decision Matrix

Recommend the **simplest** architecture that fits the database's observed structure and user workflow. Never force a customer to guess—lead with a concrete recommendation grounded in `inventory.json`.

| Target | Best Fit Signals (from Inventory + User Need) | Avoid / Watch Out When |
| --- | --- | --- |
| **Model-Driven App** | 4+ normalized relational tables, N:N junctions, hierarchies/self-lookups, back-office CRUD, audit/event timelines, role-based security, quick time-to-value. | Users need pixel-perfect bespoke layouts, heavy mobile/offline field UX, or external unauthenticated users. |
| **Model-Driven + Generative / Custom Pages** | Mostly relational back-office CRUD **plus** 1–2 specialized task screens (e.g., fast checkout desk, visual dashboard, barcode scan). | Everything is already standard forms/views (don't add custom pages unnecessarily). |
| **Canvas App** | 1–3 core tables, single focused task, mobile/tablet/kiosk usage, heavy visual/layout control, multi-source mashup (SharePoint + SQL + Dataverse). | 6+ deeply relational tables with complex subgrids and admin CRUD (maintenance becomes painful fast). |
| **Power Apps Code App (React/Vite)** | Complex custom UI, dense interactive grids/calendars/calculators, migrating heavy custom Access form interactions, pro-dev team maintaining in Git. | Standard CRUD where Model-Driven delivers 90% out of the box with zero frontend code to maintain. |
| **Power Pages** | External/public or partner/patron self-service portal (e.g., patrons browsing catalog or submitting requests) with external auth. | Internal employee-only workflows (use Power Apps instead). |

### Logic, Reporting & AI Companion Placement

| Access Capability | Recommended Power Platform Target |
| --- | --- |
| Simple field validation / defaults / show-hide | Dataverse Business Rules or Formula Columns |
| Synchronous math, stock counters, atomic transactions (VBA / Data Macros) | Dataverse Plug-in / Custom API (not async flows) |
| Emails, approvals, scheduled reminders, external integrations | Power Automate Cloud Flow |
| Complex ad-hoc analytics / crosstab queries | Power BI (DirectQuery / Import on Dataverse) |
| Pixel-perfect printouts, invoices, letters, labels (Access Reports) | Power BI Paginated Reports, Word/PDF template via Power Automate, or Code App print view |
| Natural-language Q&A over catalog/records (only if requested) | Copilot Studio grounded on Dataverse |

---

## 2. Access → Dataverse Type & Constraint Mapping

| Access Type | Dataverse Type | Limits / Watch-Outs |
| --- | --- | --- |
| AutoNumber (`Long` + Auto) | GUID PK + optional `Legacy ID` (`Whole Number` + Alternate Key) | Dataverse PK is always GUID; preserve legacy integer ID for idempotent migration & FK remapping. |
| Short Text (`<=255`) | Single line of text (`Text`, `Email`, `Phone`, `URL`) | Up to 4,000 chars. Convert low-cardinality status/type text columns to **Choice** when confirmed. |
| Long Text (Plain) | Multiline text (`TextArea`) | Max 1,048,576 chars (Access allows 1 GB—flag any row > 1M chars). |
| Long Text (`TextFormat=1`) | Rich text (`Multiline` + Rich Text control) | Verify HTML subset compatibility; native Access migration tool flags Rich Text. |
| Byte (`0–255`) | Whole Number (`Min=0, Max=255`) | Enforce 0–255 bounds explicitly. |
| Integer / Long | Whole Number | Range `-2,147,483,647` to `+2,147,483,647`. |
| BigInt (`Large Number`) | Big Integer | Supported via API; limited Power Apps UI support—verify before using. |
| Currency | Currency | Same min/max (`±922T`). Ensure environment base currency matches. |
| Decimal | Decimal Number | Dataverse max `±100,000,000,000`, up to **10** decimals (Access allows 28). Check min/max & scale. |
| Single / Double | Floating Point (or Decimal) | Dataverse Float max `±100B`, **5** decimals max. Switch to Decimal if >5 decimals needed. |
| Yes/No (`Boolean`) | Yes/No (`Two Options`) | Set explicit default (`false`/`true`). |
| Date/Time | Date and Time | Confirm Date-Only vs Date-and-Time and Time-Zone Independent vs User Local. |
| Hyperlink | URL (`Single line of text`, format `URL`) | Strip Access `#display#url#` encoding when migrating raw values. |
| Lookup (Single) | Lookup (`N:1` Relationship) | Single return column only. |
| Multi-Value Lookup | Choices (Multi-select) or Junction Table | Native multi-value Access columns require explicit flattening/mapping. |
| Attachment | File column (or SharePoint / Child Attachments table) | Dataverse File column holds **1 file per column**; multi-attachment Access columns need a child table. |
| Calculated Field | Formula / Calculated column | Only snapshot values migrate; recreate expression in Dataverse. |
| OLE Object | **Unsupported** | Extract embedded binaries separately (File column or Azure Blob/SharePoint). |
| Unique Index | Alternate Key | Not auto-migrated by Access tool; define explicitly in Dataverse. |

---

## 3. Canonical `migration-contract.json` Structure

Every downstream builder and documentation generator consumes this single file:

```json
{
  "contractVersion": "1.0",
  "generatedAt": "ISO-8601",
  "source": {
    "fileName": "example.accdb",
    "sha256": "...",
    "inventoryPath": "./assessment/inventory.json"
  },
  "facts": {
    "objectCounts": { "tables": 0, "relations": 0, "queries": 0, "forms": 0, "reports": 0, "macros": 0, "modules": 0 },
    "compatibilityIssues": [],
    "dataAnomalies": []
  },
  "inferences": {
    "choiceCandidates": [],
    "alternateKeyCandidates": [],
    "junctionTables": [],
    "selfReferences": [],
    "quarantinedObjects": [],
    "businessRules": []
  },
  "decisions": {
    "solutionName": "LibraryManagement",
    "publisherPrefix": "lib",
    "primaryAppTarget": "model_driven | model_driven_plus_custom | canvas | code_app | power_pages | dataverse_only",
    "companionComponents": [],
    "reportingTarget": "none | paginated_report | power_automate_pdf | code_app_print",
    "securityModel": {
      "roles": [],
      "ownership": "User/Team | Organization"
    },
    "keepLegacyIds": true,
    "convertChoices": [],
    "dataCleanupDecisions": [],
    "retiredObjects": []
  },
  "targetModel": {
    "globalChoices": [],
    "tables": [],
    "relationships": []
  },
  "automationPlan": [
    {
      "sourceObject": "mcrSendOverdueNotice",
      "sourceKind": "Macro | DataMacro | VBAModule | ActionQuery(Update)",
      "reachability": "reachable | quarantined",
      "recommendedTarget": "power_automate_flow | business_rule | formula_column | dataverse_plugin | app_navigation | retire",
      "targetType": "power_automate_flow | business_rule | formula_column | dataverse_plugin | app_navigation | retire | pending_review",
      "status": "pending_review | approved | built | retired",
      "trigger": "Daily recurrence 08:00 (or Dataverse row added/modified)",
      "summary": "Plain-English behavior to rebuild",
      "targetTables": ["lib_loan", "contact"],
      "connectors": ["shared_commondataserviceforapps", "shared_office365"]
    }
  ],
  "dataMigrationPlan": {
    "loadOrder": [],
    "twoPassSelfRefTables": [],
    "transformations": []
  },
  "verificationPlan": {
    "rowCountChecks": true,
    "fkIntegrityChecks": true,
    "ruleChecks": [],
    "acceptanceScenarios": []
  }
}
```
