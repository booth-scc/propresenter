# Resolume Arena from ProPresenter

How to drive an LED wall or screens in Resolume Arena from ProPresenter slide cues. Record
this church's actual composition, column map and outputs in `church-setup.md`, or in a section
added at the bottom of this file.

## Control

- **MCP server.** Arena 7.28+ ships an MCP server
  (`/Applications/Resolume Arena/mcp/resolume_arena_mcp_server` on macOS). Register it in the
  project's `.mcp.json` to control Arena directly. Arena's webserver and OSC aren't needed for
  that.
- **Saving or opening a composition needs the user's explicit OK in chat**, for that specific
  write. Describe destructive changes (clearing layers or columns, a new composition) before
  doing them.
- `composition open` can time out over MCP but still complete. Check with a column list.

## ProPresenter → Arena over MIDI

- ProPresenter macros send Note On on one channel (e.g. ch1) to a virtual MIDI port, such as
  an IAC Driver bus named "ProPresenter to Resolume".
- In Arena, enable that port as a MIDI input, then map each note to a column trigger in a
  shortcut preset.
- **One note fires one column. Keep a written column map** in a table like this:

| Note | Column | Cue |
|---|---|---|
| 1 | 1 | Walk-in (logo) |
| 2-6 | 2-6 | Countdown, Live Talk, Video, Baptism, Sermon graphic |
| 10x+y | after the service columns | Song x, level y (e.g. 5 levels: Calm, Build, Lift, Full, Peak) |
| ... | after the song columns | Communion, Blackout (an empty column ejects to black), ... |

- **Add new service cues after the song columns**, so the song columns never move and old
  presentations keep working.
- **Never cue across decks.** Arena can fire the column before the deck switch lands.
- Arena reads MIDI shortcut presets only at launch and may not remember the chosen one. After
  any restart, reselect it and send a test note.
- Arena rewrites its MIDI preferences on quit, so edit those files only with Arena closed.

## Clips and layers

- **Load weekly media in place** with `clip open` on the existing slot. That keeps the clip
  id, loop and transition settings. In 7.28, `clip copy` can insert columns and shift every
  later clip, so avoid it.
- **Set each clip's resize to Fill (or Fit, as intended).** It can read Original, which
  letterboxes 16:9 media on walls with a different aspect ratio.
- **Put the transition on the layer** (e.g. a 2 s crossfade) and leave clips Layer
  Determined, so the feel changes in one place.

## Lyrics from ProPresenter on the wall

- Add a PP screen that sends over Syphon (macOS) or NDI.
- Set it to show only the slide layer, and only in worship looks (off in every other look).
  Rerun that step whenever a look is added.
- In Arena, put the Syphon/NDI source on its own layer above the graphics, in song columns
  only. Any non-song column then ejects the lyrics.
- PP's Syphon output has no alpha. Screen and Luma Key blends may not key it. A reliable
  setup is layer blend **Alpha** plus a layer **Auto Mask** effect (Luminance).
- Position and scale the lyrics with the layer transform. Test with a real lyric slide through
  the PP HTTP API rather than guessing pixel offsets.
- If the wall is split across several outputs, check where text falls on the seams.

## Checks

- After an Arena restart:
  - Confirm it reopened the right composition.
  - Reselect the MIDI preset.
  - Check every output's video format. Hardware outputs (e.g. DeckLink) can come back
    interlaced or at the wrong resolution, so a wall may show only half the picture.
- From the PP side, the service audit should show one video note per slide.
- Some `.m4v` files play without their audio track in Arena. Re-wrap them as `.mov` (e.g.
  `avconvert -p Preset1920x1080` on macOS).
