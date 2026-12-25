---
name: propresenter
description: How to work safely in ProPresenter 7 on a church production Mac - reading and editing the workspace files (presentations, playlists, macros, looks, themes, media bins, props, stage layouts, timers) by decoding ProPresenter's protobuf files, the weekly service load (sermon slides, announcements, Planning Center items, macros on slides, audit), and checking the result live. Use for any ProPresenter task - building or fixing presentations, adding macros or looks, linking Planning Center items, restyling lyrics or themes, media bin work, MIDI macros to Resolume Arena or a lighting app. Read references/church-setup.md first for this church's names, conventions and cue rules.
---

# ProPresenter 7 production skill

ProPresenter 7 has no scripting API for editing content. Its HTTP API can read and trigger
things, but it cannot build presentations, add macros or change looks. All edits happen by
decoding the workspace's protobuf files, changing them, and writing them back.

**Start every task by reading `references/church-setup.md`.** It holds this church's
specifics: who operates, the tool folder, the libraries, screens, macro collections, MIDI note
maps, and which cues go on which slides. That file is local-only and gitignored: if it is
missing (fresh clone), copy `references/church-setup.template.md` to
`references/church-setup.md` and fill it in with the user as you learn things; ask before
assuming any convention.

Related:
- `references/church-setup.template.md` / `references/church-setup.md`: blank template, and
  this church's local (gitignored) names, paths, conventions and cue rules.
- `references/propresenter-22.md`: what changed in ProPresenter 22 (SQLite/Loro) and the pro-crud replacement path.
- `references/resolume-arena.md`: driving Resolume Arena from ProPresenter over MIDI.
- `references/lighting.md`: driving a lighting app (Lightkey, etc.) from ProPresenter over MIDI.

> **Compatibility: run `ruby workspace_probe.rb` first.** It reads the ProPresenter 22
> Workspaces registry and reports which workspace is actually active and its format. pptools
> write tools target ProPresenter 7's protobuf workspace only (schema 21.4). ProPresenter 22.x
> stores its active workspace as Loro snapshots in SQLite
> (`Workspaces/<uuid>/DocumentStore/workspace-v1.sqlite3`), which these scripts cannot read or
> safely edit. A retained PP 7 folder (`~/Documents/ProPresenter` on a migrated Mac) can still
> pass `ruby check.rb` while ProPresenter 22 never reads it — a passing check there is not a
> handoff green light.
>
> - probe says `pp22-native-loro-sqlite`: do not run pptools write tools against it. Use
>   `ruby inspect_workspace.rb` for a read-only stream inventory and the community tool
>   [pro-crud](https://github.com/davbeck/pro-crud) for supported 22 inspection/editing or an
>   import bundle. See `references/propresenter-22.md`.
> - probe says `pp7-protobuf`: run `ruby check.rb` against that same active workspace. Every
>   file should round-trip "exact" before you trust a write tool. If `check.rb` reports
>   `not_protobuf` instead, do not run any write tool until the schema and paths are updated.
>
> See `references/church-setup.md`. For building the Sunday message deck from sermon notes, use
> the separate `foh-slides` skill.

## Ground rules (every write)

1. **Quit ProPresenter before writing anything.** It rewrites the files it has open when it
   saves or quits, which silently undoes your edit or even truncates a presentation. Every
   write tool must refuse to run while `pgrep -xq ProPresenter` matches.
   - To quit on macOS, click PP's own menu item through System Events, then its confirm
     button:
     `tell application "System Events" to tell process "ProPresenter" to click menu item "Quit ProPresenter" of menu "ProPresenter" of menu bar item "ProPresenter" of menu bar 1`,
     then `... click button "OK" of (first window whose name is "")`.
   - Never send Cmd-Q or Return as blind keystrokes: if another app is in front, they land
     there. `osascript -e 'quit app "ProPresenter"'` can hang on the confirm dialog.
   - **Ask before quitting.** Someone may be working in PP or running a live service.
2. **Dry-run first.** Every write tool should have `--dry-run`. Show the user what will
   change, then do the real run.
3. **Back up first.** Copy each file you change to
   `<tools folder>/backups/<YYYY-MM-DD_HHMMSS>_before-<what>/` before saving. Restoring means
   copying the file back with PP quit.
4. **Make saves verify themselves.** Re-encode the edited document, decode it again, and abort
   on any mismatch or unknown field. Then write through a temp file and rename it. Never write
   `.pro` or config files any other way.
5. **Verify after relaunch.** Reopen PP and check the change, in the window or through the HTTP
   API. A setting that looked applied is lost if PP was still running when you wrote it.
6. **Rebuilding a presentation drops macros added to it later.** After any rebuild (a
   regenerated song, a template import, a rebuilt welcome deck), re-add the macros, then audit
   the service.
7. **Swapping a slide's image needs fresh media IDs.** PP caches thumbnails by media-element
   UUID under `Workspaces/ProPresenter-*/Thumbnails/`. If you retarget a media action but keep
   its UUIDs, PP keeps showing the old picture. Give new UUIDs whenever media changes, and
   never overwrite an image file in place under the same name.
8. **Look at the PP window before calling it done.** An audit and the file contents can both
   look right while the screen is wrong.
   - Bring PP to the front and check `name of first process whose frontmost is true`.
   - Scroll the slide grid, take a `screencapture -x`, and read the screenshot.
   - **Never click slides: the audience output is usually live.**
9. **Re-read a presentation right before rewriting it.** Operators edit in PP between your
   runs. Compare the current cue list with your plan, keep their manual changes, and say what
   you found.
10. **Live-service safety.** Don't trigger slides, looks, macros or MIDI while a service or
    rehearsal may be running unless the user says it's clear. Clear any test slide afterwards.
11. **Environment (macOS).** Stock macOS may have only system Ruby (2.6) and no python3, node
    or ffmpeg. Check what exists before writing a tool.
    - Avoid `strings` and other developer-tool commands: without Xcode command-line tools they
      pop up an install prompt. Scan bytes with Ruby instead.
    - Force UTF-8 on paths that contain en dashes or other non-ASCII characters.

## Workspace layout

Default root (macOS):
`~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter`.
Check it with the user; workspaces can be renamed or synced.

| Path | Message type | Holds |
|---|---|---|
| `Libraries/<Lib>/<Name>.pro` | `rv.data.Presentation` | presentations, one folder per library |
| `Playlists/Library` | `rv.data.PlaylistDocument` | service playlists (including Planning Center plans) and library playlists |
| `Playlists/Media`, `Playlists/Audio` | `rv.data.PlaylistDocument` | media bin, audio bin |
| `Configuration/Macros` | `rv.data.MacrosDocument` | macros and macro collections |
| `Configuration/Workspace` | `rv.data.ProPresenterWorkspace` | screens, audience looks, live look |
| `Configuration/Stage` | `rv.data.Stage.Document` | stage display layouts |
| `Configuration/Props`, `Timers`, `Messages`, `Groups`, `Labels`, `KeyMappings`, `ClearGroups`, `CCLI` | matching `*Document` types | |
| `Configuration/CommunicationDevices` | | MIDI and other devices (edit only with PP quit; keep dated backups) |
| `Themes/<Name>/Theme` | `rv.data.Template.Document` | themes |

**Media.** Keep media in a local folder (e.g. `~/Documents/ProPresenter Media/`) rather than
pointing PP at cloud-synced folders.
- OneDrive and iCloud files are often "dataless" placeholders: `ls -lO` shows `dataless`, and
  `cp` can hang on them.
- Force a download with a timeout:
  `perl -e 'alarm 100; exec @ARGV' cat SRC > DST`.

## The codec

The schema is Renewed Vision's `.proto` files, as published in the community
ProPresenter7-Proto project (MIT). Match the schema version to the installed PP version, and
re-check after every ProPresenter update.

Whatever language the tools use, the codec must:
- **Decode losslessly.** Keep each node's original bytes and re-emit untouched nodes byte for
  byte. Only re-encode nodes marked dirty, and mark every ancestor of a changed node dirty too.
- **Treat unknown fields as a hard stop** when saving, not something to drop.
- **Clone rather than invent.** For new slides, cues, playlist items or macros, clone an
  existing one and give it fresh UUIDs (uppercase). Build raw bytes only for small fields.
- **Have a round-trip check tool.** Decode and re-encode every file in the workspace and
  confirm the bytes match. Run it after any ProPresenter update.
- **Have a read-only dump tool** that prints the field tree of any file. Don't print slide text
  by default; lyrics can be long and copyrighted.

Facts about the format:
- Slide text is RTF inside the text element. To restyle, edit the formatting (font, size,
  color, alignment, frame) and check that the plain text is unchanged afterwards. Refuse boxes
  with mixed formatting rather than guessing.
- **Cue numbers are 1-based in the order the slides show** (cue group / arrangement order),
  not file order. Every `--cue N` or `--slide N` option should use that order.
- Macros on a slide are actions of type 23 that reference a macro by UUID and name.
- MIDI macro actions store their output device by UUID. If a MIDI device is recreated, every
  macro has to be repointed at the new UUID.
- Audience looks hold one screen-look entry per screen. Adding a screen means adding an entry
  to every look and to the live look.
- Planning Center plans appear as playlists. Their items are placeholders until linked to a
  library presentation. Linking in place keeps the PCO sync working.

## Tools

This skill bundles **pptools** in `pptools/` beside this file: Ruby scripts that run on stock
macOS Ruby 2.6 with no gems. If a machine keeps it elsewhere, its location is recorded in
`church-setup.md`.
- Its `README.md` has the full catalog.
- Each script's header comment is that script's documentation. Read it before running the
  script.
- Run tools from inside the `pptools/` folder (script defaults such as the template
  presentation and proto schema are resolved relative to it).
- **First use on a new machine, and after every ProPresenter update:** run
  `ruby workspace_probe.rb`, then `ruby check.rb` against the active workspace if it is PP 7.
  Every file should round-trip "exact" before you trust a write tool.
- **Defaults and note maps** in the scripts came from the church that wrote them, e.g.
  collection names, `Pre-Service/Countdown.pro`, and the LOOKS/MAP tables. Pass options, or
  edit the constants to match this church, and record what you changed in `church-setup.md`.
- When testing on a new church, prefer `--ws` on a copy of the workspace.

The toolkit covers:

| Kind | Examples |
|---|---|
| Read-only (safe while PP runs) | workspace probe (active workspace + PP7/PP22 format), audit a service (macros, MIDI notes and media per slide), list looks and macros, list themes, media bin report (missing, unused, duplicate), dump, round-trip check, send a test MIDI note |
| Presentations | build sermon slides from exported images; replace a deck's images in display order (keep the presentation UUID and non-media actions, fresh media IDs, optional slide notes); swap one cue's media for an image or video |
| Playlists | link Planning Center placeholders to library presentations; move presentations between libraries and rewrite references |
| Cues | add or remove a macro on a slide (with an option to replace the slide's existing Resolume cue); play an audio bin item from a slide; song dynamics cues on section starts |
| Macros and looks | create MIDI macros from a note map; set a screen across all looks; repoint MIDI macros at a device |
| Styling | restyle lyric boxes across a library (check text unchanged); edit theme text boxes |

When nothing fits, write a new tool in the same style:
1. Option parsing, including `--dry-run` and `--ws`.
2. A check that refuses to run while PP is running.
3. Decode the file.
4. Make the edits.
5. Print a dry-run summary.
6. Copy the original to a backup folder.
7. Do a verified save.

## Cue design (the pattern)

A common production setup is for the operator's slide clicks to drive everything:
- Slides fire macros.
- Macros change the audience look, the stage layout, and send MIDI.
- Each downstream app listens on its own MIDI channel.

Typical conventions to adopt and record in `church-setup.md`:
- **One MIDI channel per receiving app.** For example, ch1 for Resolume and ch2 for
  lighting. Never mix them.
- **One video cue per slide.** Each slide fires at most one Resolume note, so there are no
  races.
- **Separate macro collections per purpose**: service cues (video), song dynamics, lighting
  looks, screen looks and layouts. Keep event-specific cues (conferences, special services) in
  their own collection.
- **A slide-cue table** (which macro each kind of slide gets) lives in `church-setup.md`. Check
  real slides against it with the audit tool rather than assuming.
- **Look or stage-layout macros are named after what they do.** A macro's name doesn't prove
  which look it fires: list macros to check.

## Weekly service load (typical)

Get the user's scope first. A common instruction is "update slides, videos and graphics;
don't touch the macros or the songs". That means: swap media and text, keep every existing
macro, and leave song presentations alone. Don't add macros to new slides unless asked; list
the cues they'd normally get and let the user decide.

1. **Sources.**
   - Read the Planning Center plan (the user signs in themselves) and compare it item by item
     with the PP playlist for that date. PCO item notes often say what each slot needs.
   - Read the pastor's or creative team's files. Look for a README or "start here" note that
     says which versions are final, and copy cloud files locally first.
2. **Message.** If the PCO-linked message presentation already exists (often a 1-slide
   placeholder), fill it in place so the playlist link survives. Keep the pastor's slide
   numbers in the labels so operator notes ("hold slide 30") still match. Keep slide 1's
   cues.
3. **Announcements and welcome**: this week's graphics, in the order the plan gives.
4. **Videos** (bumpers, countdowns): swap the media with fresh IDs. A still background under
   PP's own countdown timer avoids the blink you get when a short video loop restarts.
5. Link any empty PCO items you built for.
6. Run the service audit, relaunch PP, and **check the window**.
7. **Songs (only when asked):** confirm arrangements with the user, then add the dynamics
   cues.

## Checking live

- **ProPresenter HTTP API.** Enable it in PP Settings > Network; the port is set there. It
  reads and triggers only.
  - Read: `/v1/playlists`, `/v1/playlist/<uuid>` (items and their presentation UUIDs),
    `/v1/presentation/<uuid>` (slide labels and notes).
  - Trigger: `/v1/playlist/<uuid>/<index>/trigger`, `/v1/presentation/active/<n>/trigger`.
  - Clear: `/v1/clear/layer/slide`, `/v1/clear/layer/media`.
  - Use it to push a test slide without touching the operator's mouse. Image thumbnails from
    the API may come back as a generic placeholder, so check images in the window.
- **MIDI.** A small MIDI sender (CoreMIDI) lets you send exactly what a macro would and watch
  the receiving app respond.
- **MIDI edit mode** (Cmd+M) in PP blocks triggers. Check it before chasing a "dead" cue.
- **Smart playlists** (folder-backed) take a while to rescan after files change, and new items
  come in unsorted.
