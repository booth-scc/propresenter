# Write the Resolume Arena MIDI shortcut preset that answers ProPresenter's MIDI macros.
#
#   ruby resolume_midi.rb [--name NAME] [--print]
#
# ProPresenter sends Note On, channel 1, over IAC "ProPresenter to Resolume". Each note triggers one column
# of the active deck (everything lives on one deck; Arena fires a column before a deck
# switch lands, so notes must never select decks):
#   Service cues (notes 1-10) -> columns 1-7
#   Song x.y (note 10x + y)    -> column 7 + 5(x - 1) + y   (Song 1 = 8-12 ... Song 5 = 28-32)
#   Communion (note 7)         -> column 33
#   Blackout (note 8)          -> column 34 (empty, so the layer ejects to black)
# Writes ~/Documents/Resolume Arena/Shortcuts/MIDI/NAME.xml (default "ProPresenter Columns").
# Arena reads presets at launch; pick it under Shortcuts > MIDI preset.

SERVICE = {
  1 => ['Walk-In', 1], 2 => ['Countdown', 2], 3 => ['Live Talk', 3], 4 => ['Video', 4],
  5 => ['Baptism', 5], 6 => ['Sermon', 6], 10 => ['Walk-Out', 7]
}.freeze
# Service cues added after the song columns, so the song columns never move.
EXTRA = { 7 => ['Communion', 33], 8 => ['Blackout', 34] }.freeze
SONGS = 5
LOOKS = %w[Calm Build Lift Full Peak].freeze
CHANNEL = 1

name = 'ProPresenter Columns'
print_only = false
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--name' then name = ARGV.shift
  when '--print' then print_only = true
  end
end

# [note, label, column]
MAP = SERVICE.map { |note, (label, col)| [note, label, col] } +
      (1..SONGS).flat_map do |x|
        LOOKS.each_with_index.map { |look, i| [10 * x + i + 1, "Song #{x}.#{i + 1} #{look}", SERVICE.size + LOOKS.size * (x - 1) + i + 1] }
      end +
      EXTRA.map { |note, (label, col)| [note, label, col] }

# Arena's RawInputMessage key: type byte 0x01 (note) << 56 | note << 8 | status byte.
def key(note)
  (1 << 56) | (note << 8) | (0x8F + CHANNEL)
end

# Written in the dialect Arena itself saves (tabs, uniqueId, no Subtarget/ValueRange): Arena
# silently skipped an earlier, looser version of this file.
def shortcut(note, path, sibling, uid)
  <<~XML.gsub(/^/, "\t\t").gsub("  ", "\t")
    <Shortcut name="Shortcut" uniqueId="#{uid}" paramNodeName="" behaviour="1028">
      <ShortcutPath name="InputPath" path="#{path}" translationType="1" allowedTranslationTypes="3"/>
      <ShortcutPath name="OutputPath" path="#{path}" translationType="1" allowedTranslationTypes="3"/>
      <ShortcutPath name="InputSiblingPath" path="#{sibling}" translationType="1" allowedTranslationTypes="-1"/>
      <ShortcutPath name="OutputSiblingPath" path="#{sibling}" translationType="1" allowedTranslationTypes="-1"/>
      <RawInputMessage key="#{key(note)}" value="0" numSteps="128"/>
    </Shortcut>
  XML
end

if print_only
  MAP.each { |note, label, col| puts format('note %3d  %-18s column %d', note, label, col) }
  exit
end

body = MAP.each_with_index.map { |(note, _label, col), i| shortcut(note, "/composition/columns/#{col}/connect", "/composition/columns/#{col}/connected", 1_793_500_000_000 + i) }.join

xml = <<~XML
  <?xml version="1.0" encoding="utf-8"?>
  <MidiShortcutPreset presetId="-#{1_900_000_000 + name.sum(99_999)}" name="#{name}">
  \t<versionInfo name="Resolume Arena" majorVersion="7" minorVersion="28" microVersion="1" revision="26535"/>
  \t<ShortcutManager name="MIDIShortcutManagerShortcuts">
  #{body.chomp}
  \t</ShortcutManager>
  </MidiShortcutPreset>
XML

path = File.expand_path("~/Documents/Resolume Arena/Shortcuts/MIDI/#{name}.xml")
File.write(path, xml)
puts "Wrote #{MAP.size} cues to #{path}"
