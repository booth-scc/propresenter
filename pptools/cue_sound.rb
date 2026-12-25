# Makes a slide play one item from an audio bin playlist (a sound effect, say) when it fires.
#
#   ruby cue_sound.rb [--dry-run] [--ws WS] --pro "Library/File.pro" [--slide 1]
#                     [--playlist "Sound Effects"] --item "Airplane Chime"
#
# --slide is the 1-based slide number in the presentation's order. Skipped when that slide
# already plays the item. Backs up the file. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      slide: 1, playlist: 'Sound Effects' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--pro' then o[:pro] = ARGV.shift
  when '--slide' then o[:slide] = ARGV.shift.to_i
  when '--playlist' then o[:playlist] = ARGV.shift
  when '--item' then o[:item] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'usage: cue_sound.rb --pro FILE --item NAME' unless o[:pro] && o[:item]
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def f_varint(num, v)
  PB.varint(num << 3) + PB.varint(v)
end

def uuid_of(msg)
  PE.get(PE.dig(msg, 'uuid'), 'string')
end

def node_for(schema, parent_type, name, bytes)
  field = schema.msg(parent_type).fields_by_name[name]
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, field.type, PB.new_stats)
  n.dirty = true
  n
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))

adoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Playlists', 'Audio')), 'rv.data.PlaylistDocument', PB.new_stats)
pl = nil
PE.each_node(adoc) do |n, _|
  next if pl || !(n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:playlist])
  pl = n
end
pl or abort "no audio playlist #{o[:playlist].inspect} (run audio_items.rb first)"
pl_uuid = uuid_of(pl.children)
items = (list = PE.dig(pl.children, 'items')) ? PE.kids(list, 'items') : []
item = items.find { |it| PE.get(it.children, 'name') == o[:item] } or
  abort "#{o[:playlist]} has no #{o[:item].inspect} (has: #{items.map { |it| PE.get(it.children, 'name') }.join(', ')})"
item_uuid = uuid_of(item.children)

pro_path = File.join(o[:ws], 'Libraries', o[:pro])
pro_orig = File.binread(pro_path)
doc = PB.decode(schema, pro_orig, 'rv.data.Presentation', PB.new_stats)
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
cues = PE.kids(doc, 'cues').to_h { |c| [uuid_of(c.children), c] }
cue = cues[order[o[:slide] - 1]] or abort "#{o[:pro]}: no slide #{o[:slide]} (#{order.size} slides)"

if PE.kids(cue.children, 'actions').any? { |a| PE.get(PE.dig(a.children, 'playlist_item.item_uuid'), 'string') == item_uuid }
  puts "#{o[:pro]}: slide #{o[:slide]} already plays \"#{o[:item]}\""
  exit
end

# Action{ type PLAYLIST_ITEM(20), playlist_item{ playlist_uuid, playlist_name, item_uuid, item_name } }
bytes = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_varint(6, 1) + f_varint(9, 20) +
        f_bytes(17, f_bytes(1, f_bytes(1, pl_uuid)) + f_bytes(2, o[:playlist]) +
                    f_bytes(3, f_bytes(1, item_uuid)) + f_bytes(4, o[:item]))
acts = cue.children.nodes.each_index.select { |i| cue.children.nodes[i].field&.name == 'actions' }
cue.children.nodes.insert(acts.last + 1, node_for(schema, 'rv.data.Cue', 'actions', bytes))
cue.dirty = true
puts "#{o[:pro]}: slide #{o[:slide]} now plays \"#{o[:item]}\" from \"#{o[:playlist]}\""

unless o[:dry]
  backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-cue-sound", __dir__)
  FileUtils.mkdir_p(backup)
  FileUtils.cp(pro_path, backup)
  puts "backup: #{backup}"
end
b = PS.save!(schema, pro_path, 'rv.data.Presentation', pro_orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{File.basename(pro_path)} #{b.join(' -> ')} bytes"
