# Lighting from ProPresenter

How to drive a lighting app (Lightkey, or anything that takes MIDI) from ProPresenter slide
cues. Record this church's project file, note map and universe details in `church-setup.md`,
or in a section added at the bottom of this file.

## Pattern

- **Wiring.** ProPresenter "lighting look" macros send Note On on their own channel (e.g. ch2)
  to a virtual MIDI port such as an IAC Driver bus "ProPresenter to Lighting". The lighting app
  binds only those notes. Leave the video channel unbound in the lighting app so the two never
  cross.
- **One note map.** Keep a single note-to-look map (e.g. 0 = Pre/Post Service, 1 = Sermon,
  2-11 = color looks, 20+ = house light levels). Make the PP macro builder and the
  lighting-side binding both read from that one map, or keep the two lists identical.
- **Macro names**, e.g. "Lights: <look name>".
- **Stacking.** House-light cues (Full / Medium / Dim / Off) work best as their own exclusive
  group, so they stack on stage color looks instead of replacing them.
- **Blackout.** If it clears only the stage group, the PP "Blackout" macro should also send
  House Off.

## Editing a lighting project file

- **Lightkey.** The project is an NSKeyedArchiver binary plist, so it can be read and
  patched. Bindings live in the project.
- **Before any edit:**
  - Generate a readable map of the patch, cues, panels and bindings, and read it rather than
    guessing cue names.
  - Quit the lighting app.
  - Write to a new output file, never over the input.
  - Back up the live file, then swap.
- **OSC.** Lightkey listens on UDP 21600 by default. Changes made over OSC are live only and
  are not saved to the project.

## Adding a look

1. The operator creates the cue in the lighting app and saves the project.
2. Add the note to the shared map.
3. Quit the lighting app and ProPresenter.
4. Update the bindings: dry run, then a real run to a new file, then back up the old file and
   swap the new one in.
5. Create the missing PP macros. Add them to slides with the cue tool.
6. Reopen the app and confirm the binding by sending a test note on the lighting channel and
   watching the cue fire.

## Verifying output

If the app sends sACN or Art-Net, a packet sniffer filtered to this Mac's source address
confirms real DMX levels. Watch for a second sender on the same universe; filter by source.
