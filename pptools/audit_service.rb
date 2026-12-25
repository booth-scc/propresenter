# Read-only: list what each slide of a service playlist sends to Resolume (and other cues).
#
#   ruby audit_service.rb [--ws WS] --service "<playlist name>"
#
# For every item: its presentation, then per slide the macros it fires, with the channel-1 MIDI
# note (Resolume column) each sends, plus media/audio playlist triggers.
require_relative 'ppstyle'

o = { ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      service: nil }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--service' then o[:service] = ARGV.shift
  else abort "unknown option #{a}"
  end
end

abort "pass --service \"<playlist name>\"" unless o[:service]
RESOLUME = { 1 => 'Walk-In', 2 => 'Countdown', 3 => 'Live Talk', 4 => 'Video', 5 => 'Baptism', 6 => 'Sermon',
             7 => 'Communion', 10 => 'Walk-Out' }.freeze

def uuid_of(msg)
  PE.get(PE.dig(msg, 'uuid'), 'string')
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
md = PB.decode(schema, File.binread(File.join(o[:ws], 'Configuration', 'Macros')), 'rv.data.MacrosDocument', PB.new_stats)
macros = PE.kids(md, 'macros').map(&:children).to_h do |m|
  notes = PE.kids(m, 'actions').map do |a|
    c = PE.dig(a.children, 'communication.midi_command') or next
    [PE.get(c, 'channel').to_i, PE.get(c, 'note').to_i]
  end.compact
  [uuid_of(m), [PE.get(m, 'name'), notes]]
end

def describe(macros, a)
  ac = a.children
  case PE.get(ac, 'type')
  when 23
    id = PE.dig(ac, 'macro.identification')
    name, notes = macros[PE.get(PE.dig(id, 'parameter_uuid'), 'string')] || ["?#{PE.get(id, 'parameter_name')}", []]
    res = notes.select { |ch, _| ch == 1 }.map { |_, n| n }
    tag = res.map { |n| n >= 11 ? "R:Song #{n / 10}.#{n % 10}" : "R:#{RESOLUME[n] || n}" }.join(',')
    tag.empty? ? name : "#{name} [#{tag}]"
  when 21 then "media playlist \"#{PE.get(PE.dig(ac, 'playlist_item'), 'playlist_name')}\""
  when 20 then "audio \"#{PE.get(PE.dig(ac, 'playlist_item'), 'playlist_name')}\""
  when 2 then "media \"#{PE.get(ac, 'name')}\""
  end
end

pdoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Playlists', 'Library')), 'rv.data.PlaylistDocument', PB.new_stats)
service = nil
PE.each_node(pdoc) do |n, _|
  service ||= n if n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:service]
end
service or abort "no playlist #{o[:service].inspect}"

PE.kids(PE.dig(service.children, 'items'), 'items').each do |it|
  ic = it.children
  name = PE.get(ic, 'name')
  if PE.kid(ic, 'header')
    puts "\n== #{name}"
    next
  end
  pres = PE.dig(ic, 'presentation') || PE.dig(ic, 'planning_center.linked_data.presentation')
  rel = pres && PE.get(PE.dig(pres, 'document_path.local'), 'path')
  unless rel
    puts "  #{name}: (no presentation)"
    next
  end
  path = File.join(o[:ws], rel)
  unless File.exist?(path)
    puts "  #{name}: missing #{rel}"
    next
  end
  doc = PB.decode(schema, File.binread(path), 'rv.data.Presentation', PB.new_stats)
  order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
  cues = PE.kids(doc, 'cues').to_h { |c| [uuid_of(c.children), c] }
  puts "  #{name} (#{rel.sub('Libraries/', '')}, #{order.size} slides)"
  order.each_with_index do |id, i|
    c = cues[id] or next
    bits = PE.kids(c.children, 'actions').map { |a| describe(macros, a) }.compact
    next if bits.empty?
    puts format('    %2d %-22s %s', i + 1, PE.get(c.children, 'name').to_s[0, 22], bits.join(' | '))
  end
end
