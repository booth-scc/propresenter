# pptools

Ruby scripts that read and edit ProPresenter 7 workspace files (protobuf) losslessly. They need
only the Ruby that ships with macOS (2.6); no gems.

Built and used weekly at one church on ProPresenter 7, schema 21.4 (`proto/version.txt`).
**These tools read the ProPresenter 7 protobuf workspace only.** ProPresenter 22 uses a native
SQLite/Loro store (`DocumentStore/workspace-v1.sqlite3`); `check.rb` detects it and stops, and
`inspect_workspace.rb` gives a read-only stream inventory. For ProPresenter 22 decoding/editing
see https://github.com/davbeck/pro-crud and `../references/propresenter-22.md`.
**After any ProPresenter update, run `ruby workspace_probe.rb` first, then `ruby check.rb` only if
the active workspace is PP 7 protobuf (a retained PP 7 folder can pass `check.rb` while PP 22
ignores it).** `check.rb` decodes and re-encodes every file in the PP 7 workspace. Everything
should come back "exact" (non-protobuf files are listed separately). If anything doesn't, get
the matching `.proto` files from the community ProPresenter7-Proto project (MIT, licence in
`proto/`) and replace `proto/`.

## Rules every write tool follows

- **Refuses to run while ProPresenter is running.** PP overwrites files it has open.
- **`--dry-run`** prints what would change and writes nothing.
- **Backs up each file it changes** to `../backups/<timestamp>_before-<what>/`, next to this
  folder. Restore by copying back with PP quit.
- **Verified save** (`PS.save!` in `ppstyle.rb`): re-encode, decode again, abort on mismatch
  or unknown field, then write through a temp file.
- **`--ws`** points at a workspace. The default is
  `~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter`.
- **Cue and slide numbers are 1-based, in the order the slides show in PP.**

Each script's header comment is its documentation. Read it before running the script.

## Defaults come from the church that wrote these

Some defaults reflect that church's names; pass options to override them:
- collection names: "Service Cues (Resolume)", "Song Dynamics (Resolume)", "Lighting Looks",
  "Looks & Layouts"
- presentation paths such as `Pre-Service/Countdown.pro`
- the media folder `~/Documents/ProPresenter Media`
- IAC port names
- the media bin template item in `ss_bin.rb` (a Sunday Screens background name)

Where a script has no option for a default, edit the constant at its top. The note maps in
`lighting_macros.rb`, `lightkey_midi.rb`, `resolume_midi.rb` and `resolume_macro.rb` are
**examples**: replace them with your own.

## Catalog

Read-only (safe while PP runs):

| Tool | Use |
|---|---|
| `check.rb` | prove the PP 7 codec round-trips every workspace file (stops on a PP 22 Loro workspace) |
| `workspace_probe.rb [--json] [--registry PATH]` | report which workspace ProPresenter actually uses: `pp22-native-loro-sqlite`, `pp7-protobuf`, etc. (also lists retained PP 7 folders that are not active) |
| `inspect_workspace.rb [--ws ROOT] [--kind K] [--list]` | read-only inventory of a PP 22 workspace's SQLite/Loro streams |
| `dump.rb TYPE FILE [--grep NAME] [--depth N]` | print a file's field tree (no slide text) |
| `audit_service.rb --service "<playlist>"` | per slide: macros fired, Resolume note, media and audio triggers |
| `looks_macros.rb [looks\|macros]` | list audience looks and macros by collection |
| `themes.rb [THEME]` | theme layouts and text boxes |
| `media.rb [--list]` | media bins; missing, unused and duplicate files |
| `pp_midi_device.rb` (no args) | MIDI macro actions and the device each points at |
| `pp_song_cues.rb --song "Title"` | a song's arrangement and current cues |
| `mp4info.rb FILE` | video duration, size and frame rate |
| `midi.rb list` / `midi.rb send NOTE [VEL] [--ch N] [--port NAME]` | CoreMIDI ports; send what a macro sends |
| `lightkey_map.rb PROJECT.lightkeyproj [--json]` | Markdown map of a Lightkey project |
| `resolume.rb` | command-line bridge to Resolume Arena's bundled MCP server |

Write tools (all take `--dry-run` and `--ws`; PP must be quit):

| Area | Tool | Does |
|---|---|---|
| Sermon | `sermon_slides.rb --src DIR --name "YYYY-MM-DD - Title"` | Message presentation from exported Slide##.png images |
| Images | `replace_images.rb --pro F --media-dir DIR IMG...` | set a deck's still images in display order. Keeps the presentation UUID and non-media cues; fresh media IDs; optional `--labels`, `--keep-names N`, `--notes N=TEXT` |
| | `cue_image.rb --pro F --cue N --image PNG` | swap one cue's media for a still |
| Video | `cue_video.rb --pro F --cue N --video FILE [--media-dir D] [--template F]` | swap one cue's media for a video |
| Playlists | `link.rb [--replace] --playlist P "Item=Lib/File.pro" ...` | link Planning Center placeholders to library presentations |
| | `link_item.rb --service P --item I --pro F` | link one PCO item |
| | `move.rb FROM_LIB TO_LIB [--all\|names]` | move presentations; rewrite playlist references |
| Cues | `cue_macro.rb --pro F --cue N --macro M [--collection C] [--replace-resolume] [--remove M2]` | add (or swap) a macro on a slide |
| | `cue_sound.rb --pro F --slide N --item I` | play an audio bin item from a slide |
| | `pp_song_cues.rb --song T --num N --levels 1,2,... [--background ITEM]` | "Song N.L" dynamics macros on section starts |
| | `clear_song_bg.rb --playlist P` | strip motion backgrounds from a set's songs |
| Macros and looks | `resolume_macro.rb --name N --note K` | new channel-1 Resolume macro |
| | `lighting_macros.rb [--model MACRO]` | create missing "Lights: ..." macros from the LOOKS map |
| | `look_macro.rb --macro M [--stage N] [--clear-audio]` | point a look macro at a stage layout |
| | `led_lyrics_looks.rb [--screen S] [--worship "A,B"]` | lyrics-only screen in worship looks, off elsewhere |
| | `pp_midi_device.rb --uuid U --name N` | repoint every MIDI macro at one device |
| Pre-service | `announce_loop.rb`, `audio_items.rb`, `audio_loop.rb`, `countdown_music.rb`, `countdown_timer.rb` | announcement loop, audio bins, countdown |
| Styling | `song_style.rb --library Songs --font/--size/...` | restyle lyric boxes (checks text unchanged) |
| | `theme_edit.rb --theme T ...` | restyle theme text boxes |
| Media | `ss_import.rb`, `ss_bin.rb` | Sunday Screens zips into a media folder and the media bin |
| | `mediamove.rb --to SUB names...` | move media files; rewrite every reference |
| Other apps | `resolume_midi.rb` | write Arena's MIDI shortcut preset from the column map |
| | `lightkey_midi.rb --in PROJECT [--out F]` | rebuild Lightkey MIDI bindings from the MAP (writes a new file) |

Libraries: `pbcodec.rb` (schema and wire codec), `ppedit.rb` (`PE` helpers), `ppstyle.rb`
(text styling and `PS.save!`).

## Writing a new tool

Copy the shape of a small one, such as `link_item.rb` or `cue_sound.rb`:
1. Option parsing.
2. The PP-running check.
3. Decode.
4. `PE` edits, marking every ancestor dirty.
5. A dry-run printout.
6. A backup folder.
7. `PS.save!`.

Clone existing nodes and give them fresh `SecureRandom.uuid.upcase` IDs, rather than building
messages from scratch.

Shared as is, with no warranty. Test on a copy of your workspace first (`--ws`).
