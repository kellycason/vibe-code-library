# Contributing

Contributions are welcome when they improve accuracy, portability, or verified
coverage.

## Evidence Standard

Every technical claim must be grounded in at least one of these sources:

1. Current first-party Microsoft documentation.
2. Target metadata that was retrieved and inspected.
3. Runtime behavior reproduced in a deployed site.

Label unverified ideas as assumptions or proposals. An HTTP success response by
itself is not proof that the portal runtime honored a change.

## Privacy And Security

Never commit:

- Tenant, environment, organization, subscription, website, app, record, role,
  or component IDs from a real deployment.
- Customer, employer, user, contact, account, or organization names.
- Environment, Dataverse, SharePoint, or portal URLs from a real tenant.
- Email addresses, usernames, passwords, tokens, secrets, upload URLs, or keys.
- Screenshots or logs that expose any of the above.

Use explicit placeholders such as `<environment-url>`, `<website-id>`,
`<relationship-schema-name>`, and `<portal-graph-client-id>`.

## Repository layout

The library is an Open Plugins marketplace. `.claude-plugin/marketplace.json` lists
each plugin, and every plugin lives under `plugins/<plugin>/`:

```text
.claude-plugin/marketplace.json
plugins/<plugin>/.plugin/plugin.json
plugins/<plugin>/skills/<skill-name>/{SKILL.md,VERSION,CHANGELOG.md,references/}
```

Current plugin-to-skill mapping:

| Plugin | Skill folder |
| --- | --- |
| `copilot-studio` | `copilot-studio-agent-engineering` |
| `power-pages` | `power-pages-code-site` |
| `code-apps` | `power-platform-code-apps` |
| `access-migration` | `access-to-power-platform` |

## Updating a skill

1. Edit the canonical files under the applicable
   `plugins/<plugin>/skills/<skill-name>/` folder.
2. Keep `SKILL.md` compact. Put detailed knowledge in `references/`.
3. Bump the skill `VERSION` using semantic versioning:
   - Patch: corrections or clearer guidance.
   - Minor: a new validated workflow or integration.
   - Major: a breaking package or workflow change.
4. Update the skill `CHANGELOG.md`.
5. Update `version` in the plugin's `plugins/<plugin>/.plugin/plugin.json` to
   match the new skill `VERSION` (the validator enforces this).
6. Run `node scripts/validate-skill.mjs`.
7. Open a pull request describing documentation evidence and runtime evidence
   separately.

## Release

After merging, create and push the matching tag:

```text
<skill-name>-v<version>
```

Supported release tags are currently:

```text
power-pages-code-site-v<version>
power-platform-code-apps-v<version>
copilot-studio-agent-engineering-v<version>
access-to-power-platform-v<version>
```

The release workflow validates every skill and publishes all ZIP packages so
the landing page's latest-release links and manual installs remain valid.
