# ProPresenter 22 workspaces

ProPresenter 22 replaced the ProPresenter 7 protobuf workspace layout with a native SQLite +
Loro store. The bundled `pptools/` scripts read and write the legacy protobuf workspace only.
Do not point a write tool at a ProPresenter 22 workspace.

## What a 22 workspace looks like

Checked against ProPresenter 22.1:

- Workspace root:
  `~/Library/Application Support/RenewedVision/ProPresenter/Workspaces/<uuid>/`
- `DocumentStore/workspace-v1.sqlite3` holds the documents in the `workspace_streams` table:
  `document_id` (16-byte blob), `scope` (0 shared, 1 client), `kind`, `core_path`,
  `snapshot` (Loro blob), `version_vector`, `sha256`, `byte_count`, `updated_at_ms`. The file is
  typically tens to hundreds of MB depending on library size.
- Every `snapshot` begins with `6c6f726f` (`loro`). It is **not** protobuf, so
  `pbcodec.rb`/`check.rb` cannot decode it. Kinds present include `Presentation`, `Theme`,
  `Workspace`, `Macros`, `Stage`, `Props`, `Groups`, `Labels`, `Messages`, `PlaylistLibrary`,
  `PlaylistMedia`, `PlaylistAudio`, `PlaylistTemplates`, `LibraryData`,
  `CommunicationDevices`, `Timers`, `Calendar`, `Ccli`, `ClearGroups`, `KeyMappings`,
  `TestPatterns`.
- Legacy folders (`Libraries/`, `Playlists/`, `Configuration/`) exist but are empty
  placeholders. `DocumentStore/` also has `media-projection-cache-v1.json`; `MediaStore/` is a
  RocksDB-style store. `registry-v1.sqlite3` sits beside the workspace roots.
- The workspace upgrade is one-time; a retained ProPresenter 7 workspace (for example
  `~/Documents/ProPresenter` on macOS) may still exist and can even pass
  `ruby check.rb "$PWD/proto" "$HOME/Documents/ProPresenter"`. `pptools` can still read/edit
  that retained folder with `--ws`, but ProPresenter 22 never reads it: edits there do not
  appear in the active PP 22 workspace, and vice versa.

## What works with the bundled tools

- `ruby inspect_workspace.rb [--ws ROOT] [--kind KIND] [--list]` — read-only inventory of
  `workspace_streams` (kinds, paths, sizes, timestamps, Loro magic check). It does not decode
  Loro content.
- `ruby check.rb` detects a 22 workspace and stops with this explanation instead of reporting
  thousands of `not_protobuf` files.
- All other `pptools` scripts assume a PP7 protobuf workspace and are not safe on 22.

## Finding the active workspace

Run `ruby workspace_probe.rb` from `pptools/`. It reads
`~/Library/Application Support/RenewedVision/ProPresenter/Workspaces/registry-v1.sqlite3`
(`meta.active_local_uuid` selects the workspace row; schema version and snapshot magic are
reported) and prints a `format`: `pp22-native-loro-sqlite` for a ProPresenter 22 native
workspace, `pp7-protobuf` for a ProPresenter 7 workspace, or another/unknown format. It also
lists retained PP 7 folders as **not active**. The legacy plist key `userWorkspaces` may still
point at an old `~/Documents/ProPresenter`, but that is only a one-time upgrade hint; the
registry is authoritative. Never treat a passing `check.rb` on a retained PP 7 folder as a
green light for the active 22 workspace.

## ProPresenter 22 tooling: pro-crud

The community project [davbeck/pro-crud](https://github.com/davbeck/pro-crud) (MIT, requires
macOS 14 or newer) handles native ProPresenter 22 SQLite/Loro workspaces as well as
ProPresenter 21 protobuf documents. Install it from its release `.pkg` (the installer links
its bundled `pro-crud` and `propresenter-api` skills into detected agent skill folders). Check
`pro-crud --version`, run `pro-crud <subcommand> --help`, and read its bundled docs/skills
before composing commands; flags and capabilities change between releases.

Useful inspection commands (read-only):

```bash
pro-crud workspace inspect /exact/workspace/root   # storage: native-loro-sqlite
pro-crud workspace inventory /exact/workspace/root --projections
pro-crud workspace contents /exact/workspace/root
pro-crud workspace dump /exact/workspace/root [--stream UUID]
```

It supports creating presentations (`.pro`, `.probundle`), themes and playlists, rendering,
validating, exporting/importing bundles, and a limited set of native edit batches (metadata,
cue groups/arrangements, slide notes/text, playlist overlays). **Native media replacement and
most native-store writes are deliberately gated.** For native writes, quit ProPresenter and
keep it closed until the edit finishes (the background Workspaces service can stay running).
Other native workflows use ProPresenter's export/import path.

## Validated handoff for new presentations

**Scope:** the route below makes a **new presentation** the operator imports into PP 22 (one
cue per slide image). In-place replacement of an existing Planning Center–linked placeholder's
slide images is not part of it: pro-crud's supported native edit families do not include media
replacement (only removing a media action). If in-place fill is ever required, the honest
fallback is to import the bundle, then re-link the Planning Center placeholder to it in the
ProPresenter 22 UI and verify the link. Importing a new presentation must not be assumed to
preserve a PCO link.

**Validated route (foh-slides sermon deck → `.probundle` → PP 22 UI import):**

1. **Render real slides.** Export the `.pptx` through Microsoft PowerPoint (AppleScript
   `save <presentation> in POSIX file X as save as PDF`), then rasterise every PDF page with
   PyMuPDF to full-bleed 1920×1080 PNGs `Slide01.png`, `Slide02.png`, … at 2× for a 960×540 pt
   PDF. `foh-slides/scripts/pp22_handoff.py` does this and checks page/image count and
   16:9 / 1920×1080. Gotchas: PowerPoint's AppleScript `save as PNG` silently writes nothing;
   Keynote may refuse a python-pptx deck (`file format is invalid`); and PowerPoint's first
   save into a folder opens a **Grant File Access** dialog (in the folder picker, go up to the
   parent folder so the target folder is selectable, then *Grant Access*; once per folder).
   `verify.py` previews are not a valid source (they are 120 DPI approximations).
2. **Build one cue per slide image with pro-crud.** The validated sequence per slide:
   ```bash
   pro-crud create presentation --output deck.pro --name "YYYY-MM-DD - Title" \
     --size 1920x1080 --target-version 22
   # rename the cue group to "Sermon" (edit rename --path <group> --name Sermon)
   # for slides 2..N:
   pro-crud edit add-slide deck.pro --group <group> --output deck.pro --replace
   # for each slide N:
   pro-crud edit add-element deck.pro --path <base_slide> \
     --name "Slide N image" --bounds 0,0,1920,1080 --color '#000000' \
     --output deck.pro --replace
   pro-crud edit set-media deck.pro \
     --path <base_slide>/elements[index=0]/element/fill/media \
     --source SlideNN.png --output deck.pro --replace
   pro-crud bundle deck.pro --output "Title.probundle" --target-version 22
   ```
   Use the actual element path from `pro-crud dump --format json` rather than assuming the
   index. **Do not** build image slides as a `background-media` action + `set-media` on
   `/actions[...]/media/element`: it imports and renders, but ProPresenter shows blank
   checkerboard thumbnails for those slides. A full-bleed shape element with a media fill
   (`add-element` then `set-media .../element/fill/media`) shows the image in the PP slide
   thumbnails and renders correctly. `foh-slides/scripts/pp22_handoff.py` wraps all of the
   above and validates + renders the bundle (the script rejects a mean pixel delta above
   2.5/255; a 29-slide deck measured at most ~1.3/255) before finishing. Do not name the
   working `.pro` with a leading dot: `pro-crud bundle` rejects it as an unsafe workspace entry.
   **Presentation name gotcha:** ProPresenter names the imported presentation after the
   **`.pro` payload filename inside the bundle** — not the `.probundle` filename and not the
   document's internal name. `pp22_handoff.py` therefore moves the work file to `<name>.pro`
   (the `--name` value) before bundling and checks the archive contains it.
   **Cue-label gotcha:** the label under each thumbnail is the `presentationSlide` action's
   `label.text`. `edit add-slide` names each slide `Slide 1`…`Slide N`; if you build cues by
   duplicating instead, patch each action's label
   (`edit patch … --json '{"label":{"text":"Slide N"}}'`) or every slide will show as “Slide 1”
   in ProPresenter.
3. **Import into ProPresenter 22 on a quiet machine.** Open the `.probundle` in PP 22
   (`open -a ProPresenter "Title.probundle"` or double-click); the **Import Presentation**
   dialog asks for **Library** and **Playlist** (it defaults to the currently selected library;
   pick explicitly — for sermon decks choose the church's message library and, usually,
   `No Playlist`, unless the service playlist is intended). Click **OK**. An "Importing
   Presentations" progress window appears; the presentation is added to the library under the
   payload's name with the image PNGs copied into the workspace's `Media/Assets/`. Verified
   with ProPresenter 22.1 on macOS 26.5, PowerPoint 16.x and pro-crud 0.5.0 (December 2026): a
   3-slide trial and a real 29-slide sermon deck imported cleanly; cues appeared in order with
   the right labels and full-bleed thumbnails, and `pro-crud render ROOT --native-stream
   <docID>` rendered every slide matching the exported PNGs. Operator gotchas: `open -a` only
   fires the dialog while PP is idle; after an interrupted import, dismiss any leftover Import
   Presentation dialogs (Cancel) rather than clicking through a popup with accessibility
   automation, or PP's main thread can sit in menu tracking until Escape is sent. Confirm
   success read-only with `pro-crud workspace contents ROOT` (look for the expected
   `logicalPath` and cue count) or by the thumbnails in the PP window.
4. **Operator line:** *open `<Title>.probundle` in ProPresenter 22, pick the destination Library
   and Playlist in the Import Presentation dialog, click OK; speaker notes do not transfer.*
   Keep the `.pptx` and cue sheet as the fallback and for the notes.

Remove throwaway trial imports from the library when the test is done. **Do not** hand-edit
Loro snapshots or point the Ruby `pptools` writers at the active 22 workspace.
