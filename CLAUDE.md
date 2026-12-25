## Agent skills

### Issue tracker

GitHub Issues at `yige5d/XTBox-refresh`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five-role triage vocabulary. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout (`GLOSSARY.md` + `docs/adr/`). See `docs/agents/domain.md`.

## Path ownership

- 网页版 agent owns `web/index.html`, `web/src/**`, `web/tests/**`, `web/README.md`, `web/src/CONTRACT.md`.
- App/release side owns `XiaoteBox/**`, `XiaoteBox.xcodeproj/**`, `project.yml`, `tools/*.swift`, `scripts/**`, release docs (`docs/版本记录.md`, `docs/已知未修问题.md`) and root README release sections.
- Frozen/generated: `web/vendor/**` (sha256 protected), `web/fw/**`, `web/fw/manifest.json`, `web/src/tokens.json`, `web/src/styles/tokens.css` — do not hand-edit; sync from Swift/firmware with the existing tools.
- Cross-boundary changes use GitHub labels `area:web`, `area:ios`, `area:shared`; use separate workspaces (`/vol1/@appshare/ClaudeCode/XTBox-refresh-repo` for App, `/vol1/@appshare/ClaudeCode/XTBox-refresh-web` for web).
- See `docs/agents/ownership.md` for the full table and handoff rules.
