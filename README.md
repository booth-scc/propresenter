# propresenter

A skill for working safely in ProPresenter on a church production Mac, plus **pptools**, the
Ruby scripts it uses to edit ProPresenter's files: presentations, playlists, macros, looks,
themes, media bins, stage layouts and timers.

Adapted from the "ProPresenter skill pptools" zip by Churchfront (shared as-is, no warranty,
2026-12-25). The proto schema is MIT (`pptools/proto/LICENSE-ProPresenter7-Proto`).

## Layout

```
SKILL.md                             agent-facing process and ground rules
references/church-setup.template.md  blank template for one church's names, paths, conventions and cue rules
references/church-setup.md           your church's filled-in copy (gitignored — copy the template)
references/propresenter-22.md        ProPresenter 22 workspaces (SQLite/Loro) and pro-crud
references/resolume-arena.md         driving Resolume Arena over MIDI and its MCP server
references/lighting.md               driving Lightkey or another MIDI lighting app
pptools/                             Ruby scripts (stock macOS Ruby 2.6, no gems) + proto/ schema
```

## Use

On a fresh clone, create your local setup file from the template (it is gitignored, so your
church's details stay on your machine), then fill it in as you learn the church:

```bash
cd ~/.agents/skills/propresenter
cp references/church-setup.template.md references/church-setup.md
```

Read `references/church-setup.md` first. Before any tool on a new machine:

```bash
cd ~/.agents/skills/propresenter/pptools
ruby workspace_probe.rb   # which workspace is active, PP 7 or PP 22?
ruby check.rb             # only when the active workspace is PP 7 protobuf
```

Every PP workspace file should round-trip `exact`. Read-only tools are safe while
ProPresenter runs; write tools need PP quit, `--dry-run` first, and back up to `backups/`
automatically. `pptools/README.md` has the full catalog; each script's header is its docs.

## ProPresenter 7 vs ProPresenter 22

- **ProPresenter 7** stores the workspace as protobuf files under
  `~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter` (or the
  root reported by `workspace_probe.rb`). `pptools` reads and edits that format; `ruby check.rb`
  proves the codec round-trips every file before you trust a write tool.
- **ProPresenter 22** replaced it with a native SQLite + Loro store
  (`Workspaces/<uuid>/DocumentStore/workspace-v1.sqlite3`). `pptools` cannot read or safely edit
  it: `ruby check.rb` stops on a 22 workspace, `ruby inspect_workspace.rb` gives a read-only
  stream inventory, and `ruby workspace_probe.rb` reports which workspace is actually active.
  A retained ProPresenter 7 folder (e.g. `~/Documents/ProPresenter`) can still pass `check.rb`
  while ProPresenter 22 ignores it — that is not a handoff green light.
- **For ProPresenter 22 decks**, use `pro-crud` (community, MIT,
  https://github.com/davbeck/pro-crud) with the `foh-slides` handoff script. The validated
  route and its gotchas are in `references/propresenter-22.md`.

## Adapting for a church

1. Copy `references/church-setup.template.md` to `references/church-setup.md` (gitignored) and
   replace the `TODO`s with the church's libraries, screens, looks, MIDI device/UUID, channel
   map, macro collections and slide-cue rules.
2. Override hardcoded author defaults per run or at the top of the scripts: collection names
   (`Service Cues (Resolume)`, `Song Dynamics (Resolume)`, `Lighting Looks`, `Looks & Layouts`),
   template `Service Elements/Announcements.pro`, media folder `~/Documents/ProPresenter Media`,
   IAC bus names, and the note maps in `lighting_macros.rb`, `lightkey_midi.rb`,
   `resolume_midi.rb`, `resolume_macro.rb`.
3. Always test against a copy of the workspace with `--ws` first.

## Relation to foh-slides

`foh-slides` builds the Sunday sermon deck as a `.pptx` plus a cue sheet. The handoff depends on
what `ruby workspace_probe.rb` reports:

- **PP 22 native (`pp22-native-loro-sqlite`):** `foh-slides/scripts/pp22_handoff.py "<deck>.pptx"
  --name "<Presentation name>"` exports real 1920×1080 PNGs through PowerPoint and builds a
  `.probundle` with pro-crud; the operator opens it in ProPresenter 22 and picks the Library and
  Playlist in the Import Presentation dialog. New presentation only; speaker notes do not
  transfer.
- **PP 7 (`pp7-protobuf`, after `check.rb` passes on that active workspace):**
  - `ruby sermon_slides.rb --src DIR --name "YYYY-MM-DD - Title"` builds a native `.pro`.
  - `ruby replace_images.rb --pro "Message/File.pro" --media-dir ... Slide01.png ... --notes N=TEXT`
    fills an existing Planning Center–linked placeholder while keeping its cues and macros.

The `.pptx` plus cue sheet remains the universal fallback.
