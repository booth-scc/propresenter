# Set the "LED Lyrics" screen (ProPresenter Syphon - 2 -> Resolume "Lyrics" layer) in every audience look:
#   worship looks  -> Slide layer only (transparent background, so Arena gets just the lyrics),
#                     using the same theme override as that look's Main Screens (if any)
#   all other looks -> every layer off
# Also updates the live look so the change shows without re-firing a look.
#
#   ruby led_lyrics_looks.rb [--dry-run] [--ws WS] [--screen "LED Lyrics"] [--worship "Look A,Look B"]
#
# Re-runnable. Backs up Workspace first. Quit ProPresenter before a real run.
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      screen: 'LED Lyrics', worship: ['Worship'] }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--screen' then o[:screen] = ARGV.shift
  when '--worship' then o[:worship] = ARGV.shift.split(',').map(&:strip)
  else abort "unknown option #{a}"
  end
end
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def raw(n)
  n.tag_raw + n.payload
end

def uuid(msg, name)
  PE.get(PE.dig(msg, name), 'string')
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
wpath = File.join(o[:ws], 'Configuration', 'Workspace')
worig = File.binread(wpath)
ws = PB.decode(schema, worig, 'rv.data.ProPresenterWorkspace', PB.new_stats)

screens = PE.kids(ws, 'pro_screens').to_h { |n| [PE.get(n.children, 'name'), uuid(n.children, 'uuid')] }
led = screens[o[:screen]] or abort "no screen #{o[:screen].inspect} (have: #{screens.keys.join(', ')})"
main = screens['Main Screens'] or abort 'no Main Screens screen'
missing = o[:worship] - PE.kids(ws, 'audience_looks').map { |n| PE.get(n.children, 'name') }
abort "no look(s): #{missing.join(', ')}" unless missing.empty?

field = schema.msg('rv.data.ProAudienceLook').fields_by_name['screen_looks']
looks = PE.kids(ws, 'audience_looks')
looks += [PE.kid(ws, 'live_audience_look')].compact
changed = 0
looks.each do |ln|
  look = ln.children
  name = PE.get(look, 'name')
  worship = o[:worship].include?(name)
  sls = PE.kids(look, 'screen_looks')
  old = sls.find { |n| uuid(n.children, 'pro_screen_uuid') == led }
  src = sls.find { |n| uuid(n.children, 'pro_screen_uuid') == main }
  bytes = f_bytes(1, f_bytes(1, led))
  theme = ''
  if worship
    if src
      th = src.children.nodes.select { |n| [5, 6].include?(n.num) }
      bytes += th.map { |n| raw(n) }.join
      theme = th.empty? ? '' : ' (Main Screens theme)'
    end
    bytes += PB.varint(7 << 3) + PB.varint(1) # presentation_foreground_enabled
  end
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  nn = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  nn.field = field
  nn.children = PB.decode(schema, bytes, field.type, PB.new_stats)
  nn.dirty = true
  next if old && raw(old) == raw(nn)

  if old
    look.nodes[look.nodes.index(old)] = nn
  else
    last = look.nodes.rindex { |n| n.num == field.num }
    look.nodes.insert(last ? last + 1 : look.nodes.size, nn)
  end
  ln.dirty = true
  changed += 1
  label = ln.field.name == 'live_audience_look' ? "#{name} (live)" : name
  puts "  #{label.ljust(24)} #{o[:screen]}: #{worship ? "Slide only#{theme}" : 'off'}"
end
abort 'nothing to change' if changed.zero?

unless o[:dry]
  dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-led-lyrics-looks", __dir__)
  FileUtils.mkdir_p(dir)
  FileUtils.cp(wpath, dir)
  puts "backup: #{dir}"
end
b = PS.save!(schema, wpath, 'rv.data.ProPresenterWorkspace', worig, ws, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{changed} looks; Workspace #{b.join(' -> ')} bytes"
