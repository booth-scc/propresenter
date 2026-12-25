# Makes the countdown slide (the one after "Announcements") start an audio playlist, so the
# countdown has its own music in place of the pre-service worship songs.
#
#   ruby countdown_music.rb [--dry-run] [--ws WS] [--playlist "Countdown Music"]
#                           [--pro "Pre-Service/Countdown.pro"]
#
# Make the playlist first: ruby audio_items.rb --playlist "Countdown Music" --dir DIR --loop
# Skipped when already done. Backs up the file. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      playlist: 'Countdown Music', pro: 'Pre-Service/Countdown.pro' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--playlist' then o[:playlist] = ARGV.shift
  when '--pro' then o[:pro] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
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
pl_uuid = nil
PE.each_node(adoc) do |n, _|
  next if pl_uuid || !(n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:playlist])
  pl_uuid = uuid_of(n.children)
end
pl_uuid or abort "no audio playlist #{o[:playlist].inspect} (run audio_items.rb first)"

pro_path = File.join(o[:ws], 'Libraries', o[:pro])
pro_orig = File.binread(pro_path)
doc = PB.decode(schema, pro_orig, 'rv.data.Presentation', PB.new_stats)
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
cues = PE.kids(doc, 'cues').to_h { |c| [uuid_of(c.children), c] }
ann_i = order.index { |id| PE.get(cues[id].children, 'name') == 'Announcements' } or abort "#{o[:pro]}: no Announcements slide"
cd = cues[order[ann_i + 1]] or abort "#{o[:pro]}: nothing after the Announcements slide"
cd_name = PE.get(cd.children, 'name')

if PE.kids(cd.children, 'actions').any? { |a| PE.get(PE.dig(a.children, 'playlist_item.playlist_uuid'), 'string') == pl_uuid }
  puts "#{o[:pro]}: \"#{cd_name}\" already triggers \"#{o[:playlist]}\""
  exit
end

# Action{ type PLAYLIST_ITEM(20), playlist_item{ playlist_uuid, playlist_name } }: plays the playlist from its first song.
bytes = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_varint(6, 1) + f_varint(9, 20) +
        f_bytes(17, f_bytes(1, f_bytes(1, pl_uuid)) + f_bytes(2, o[:playlist]))
acts = cd.children.nodes.each_index.select { |i| cd.children.nodes[i].field&.name == 'actions' }
cd.children.nodes.insert(acts.last + 1, node_for(schema, 'rv.data.Cue', 'actions', bytes))
cd.dirty = true
puts "#{o[:pro]}: \"#{cd_name}\" now triggers \"#{o[:playlist]}\""

unless o[:dry]
  backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-countdown-music", __dir__)
  FileUtils.mkdir_p(backup)
  FileUtils.cp(pro_path, backup)
  puts "backup: #{backup}"
end
b = PS.save!(schema, pro_path, 'rv.data.Presentation', pro_orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{File.basename(pro_path)} #{b.join(' -> ')} bytes"
