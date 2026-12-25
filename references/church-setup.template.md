# Church setup

This file holds everything specific to one church. The main skill stays generic.

**Keep your filled-in copy local.** `references/church-setup.md` is gitignored so a church's
names, machines and decisions are never published with the skill. On a fresh clone:

```bash
cp references/church-setup.template.md references/church-setup.md
```

Then replace every `TODO` with the church's answers as you learn them, recording the date.
When a rule is unclear, ask, then write the answer down.

## People and scope

- Church: TODO
- Who operates ProPresenter, and who may be editing in PP while you work: TODO
- Who sends sermon slides and graphics, and where they arrive (folder, email, Teams/Slack): TODO
- The usual weekly instruction (e.g. "update slides and videos; don't touch macros or
  songs"): TODO
- Changes that always need a yes first (beyond the skill's ground rules): TODO

## Machines and paths

- ProPresenter version and workspace format: TODO — run `ruby workspace_probe.rb` (in
  `pptools/`) from the skill folder. `pp22-native-loro-sqlite` means ProPresenter 22's native
  SQLite/Loro store (see `references/propresenter-22.md`; the Ruby `pptools` write tools do not
  edit it). `pp7-protobuf` means the ProPresenter 7 protobuf workspace that `pptools` edits
  after `ruby check.rb` passes on that same active workspace.
- Workspace root (if not the default): TODO — the probe prints the active root and reads
  `~/Library/Application Support/RenewedVision/ProPresenter/Workspaces/registry-v1.sqlite3`.
  A legacy plist hint or an old `~/Documents/ProPresenter` folder can be retained without
  being active.
- pptools folder (the scripts that edit PP files): TODO (default:
  `~/.agents/skills/propresenter/pptools`; run scripts from inside it)
- `ruby check.rb` last run clean on (date, PP version): TODO — only meaningful for the active
  PP 7 protobuf workspace; a passing check on a retained PP 7 folder is **not** a green light
  for ProPresenter 22.
- pro-crud path/version (for ProPresenter 22): TODO (e.g. `pro-crud --version`)
- pptools defaults or note maps changed for this church: TODO
- Backups folder: TODO (default: `<tool folder>/../backups/`)
- Local media folder: TODO (e.g. `~/Documents/ProPresenter Media/`)
- Cloud folders with incoming files (watch out for dataless files): TODO
- Planning Center service type and plan URL pattern: TODO
- PP HTTP API port: TODO

## Libraries

| Library | What lives there |
|---|---|
| TODO (e.g. Songs) | |
| TODO (e.g. Message) | |
| TODO (e.g. Service Elements) | |

Recurring presentations (welcome, countdown, announcements, closing, bumper): TODO list with
paths.

## Screens and looks

| Screen | Output | Purpose |
|---|---|---|
| TODO (e.g. Main Screens) | | |
| TODO (e.g. Stage / Lyrics key) | | |

Audience looks and what each one shows: TODO (run a look and macro listing tool and summarize
here).

Stage layouts, by name and number: TODO. Which ones have a slide-notes box: TODO.

## MIDI

- PP MIDI device name and UUID: TODO
- Ports (e.g. IAC Driver buses) and what listens on each: TODO
- Channel map (e.g. ch1 = Resolume, ch2 = lighting): TODO

## Macro collections

| Collection | Contents | Notes |
|---|---|---|
| TODO (e.g. Service Cues) | | |
| TODO (e.g. Song Dynamics) | | |
| TODO (e.g. Lighting Looks) | | |
| TODO (e.g. Looks & Layouts) | | |

## Slide cue rules

| Slide | Video (ch1) | Lighting (ch2) | Screen look macro |
|---|---|---|---|
| Countdown / walk-in | TODO | TODO | TODO |
| Welcome / announcements | TODO | TODO | TODO |
| Each song, slide 1 | TODO | TODO | TODO |
| Bumper / video | TODO | TODO | TODO |
| Message slide 1 | TODO | TODO | TODO |
| Communion / response | TODO | TODO | TODO |
| Walk-out | TODO | TODO | TODO |

## Weekly load notes

- Where each week's files come from, and how the final versions are marked: TODO
- Series graphics, fonts and templates: TODO
- The operator's taste and recurring requests: TODO

## Decisions log

Record dated decisions and gotchas here, e.g. "2026-01-04: countdown uses a still
background; videos blinked on loop restart."
