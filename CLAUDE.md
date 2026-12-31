## Agent skills

### Issue tracker

GitHub Issues at `yige5d/XTBox-refresh`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five-role triage vocabulary. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout (`GLOSSARY.md` + `docs/adr/`). See `docs/agents/domain.md`.

## Path ownership

- This repository is App/release-only. The web client, `web/` directory, GitHub Pages workflow, and separate web workspace were removed on 2026-12-26.
- App/release side owns `XiaoteBox/**`, `XiaoteBox.xcodeproj/**`, `project.yml`, `tools/*.swift`, `scripts/**`, `.github/**`, `docs/**`, and root `README.md`.
- Firmware metadata must stay synchronized with `XiaoteBox/Resources/Firmware/`, `XiaoteBox/Resources/DialFirmware/` and `XTFirmwareCatalog.swift`. Firmware binaries (box + dial) are not MIT-licensed.
- See `docs/agents/ownership.md` for the full ownership/verification rules.
