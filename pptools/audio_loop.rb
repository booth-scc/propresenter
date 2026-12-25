# Pre-service music for the announcement loop.
#
#   ruby audio_loop.rb [--dry-run] [--ws WS] [--playlist "Pre-Service Worship"]
#                      [--pro "Pre-Service/Countdown.pro"]
#
# 1. Adds an empty audio bin playlist (ProPresenter's audio bin ignores folder-linked smart
#    playlists, so import the songs into it in ProPresenter). Once it has items, sorts them
#    by name and makes each play into the next when it ends, the last back to the first.
# 2. The "Announcements" slide of --pro also triggers that audio playlist.
# 3. The countdown slide (the cue after it) clears audio first, so the countdown's own
#    music doesn't play over the worship songs.
#
# Run it, import the songs in ProPresenter, quit, and run it again.
# Each step is skipped when already done. Backs up both files. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      playlist: 'Pre-Service Worship',
      pro: 'Pre-Service/Countdown.pro' }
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

def new_uuid
  SecureRandom.uuid.upcase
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

def find_playlist(doc, name)
  hit = nil
  PE.each_node(doc) do |n, chain|
    next if hit || !(n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == name)
    hit = [n, chain]
  end
  hit
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-audio-loop", __dir__)

# --- the audio playlist ----------------------------------------------------------------
audio_path = File.join(o[:ws], 'Playlists', 'Audio')
audio_orig = File.binread(audio_path)
adoc = PB.decode(schema, audio_orig, 'rv.data.PlaylistDocument', PB.new_stats)
pl, chain = find_playlist(adoc, o[:playlist])
if pl && (sd = PE.kid(pl.children, 'smart_directory'))
  # An earlier version linked the playlist to a folder; ProPresenter won't open that in the audio bin.
  pl.children.nodes.delete(sd)
  (chain + [pl]).each { |h| h.dirty = true }
  puts "#{o[:playlist]}: folder link removed (import the songs in ProPresenter)"
end
if pl
  pl_uuid = uuid_of(pl.children)
  list = PE.dig(pl.children, 'items')
  items = list ? PE.kids(list, 'items') : []
  if items.empty?
    puts "#{o[:playlist]}: exists, no songs yet (import them in ProPresenter)"
  else
    sorted = items.sort_by { |it| PE.get(it.children, 'name').downcase }
    if sorted != items
      slots = items.map { |it| list.nodes.index(it) }
      slots.zip(sorted).each { |i, it| list.nodes[i] = it }
      items = sorted
    end
    holders = chain + [pl, PE.kid(pl.children, 'items')]
    holders.each { |h| h.dirty = true }
    items.each_with_index do |it, i|
      cn = PE.kid(it.children, 'cue') or next
      c = [*holders, it, cn]
      PE.set(cn.children, 'completion_target_type', i == items.size - 1 ? 4 : 1, c) # NEXT, or FIRST to loop
      PE.set(cn.children, 'completion_action_type', 1, c)                           # after the last action ends
      PE.set(cn.children, 'completion_time', 0.0, c)
    end
    puts "#{o[:playlist]}: #{items.size} songs sorted, each plays into the next, last loops to first"
  end
else
  pl_uuid = new_uuid
  bytes = f_bytes(1, f_bytes(1, pl_uuid)) + f_bytes(2, o[:playlist]) + f_bytes(13, '')
  root_list = PE.dig(adoc, 'root_node.playlists') or abort 'audio playlist document has no playlist list'
  n = node_for(schema, 'rv.data.Playlist.PlaylistArray', 'playlists', bytes)
  root_list.nodes << n
  PE.kid(adoc, 'root_node').dirty = true
  PE.kid(PE.dig(adoc, 'root_node'), 'playlists').dirty = true
  puts "#{o[:playlist]}: added (import the songs in ProPresenter)"
end

# --- the countdown presentation ----------------------------------------------------------
pro_path = File.join(o[:ws], 'Libraries', o[:pro])
pro_orig = File.binread(pro_path)
doc = PB.decode(schema, pro_orig, 'rv.data.Presentation', PB.new_stats)
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
cues = PE.kids(doc, 'cues').to_h { |c| [uuid_of(c.children), c] }
ann_i = order.index { |id| PE.get(cues[id].children, 'name') == 'Announcements' } or abort "#{o[:pro]}: no Announcements slide (run announce_loop.rb)"
ann = cues[order[ann_i]]
cd = cues[order[ann_i + 1]] or abort "#{o[:pro]}: nothing after the Announcements slide"
pro_changed = false

add_action = lambda do |cue_node, bytes, first: false|
  an = node_for(schema, 'rv.data.Cue', 'actions', bytes)
  acts = cue_node.children.nodes.each_index.select { |i| cue_node.children.nodes[i].field&.name == 'actions' }
  at = first ? acts.first : acts.last + 1
  cue_node.children.nodes.insert(at, an)
  cue_node.dirty = true
  pro_changed = true
end

if PE.kids(ann.children, 'actions').any? { |a| PE.get(PE.dig(a.children, 'playlist_item.playlist_uuid'), 'string') == pl_uuid }
  puts "#{o[:pro]}: Announcements already triggers \"#{o[:playlist]}\""
else
  add_action.call(ann, f_bytes(1, f_bytes(1, new_uuid)) + f_varint(6, 1) + f_varint(9, 20) +
                       f_bytes(17, f_bytes(1, f_bytes(1, pl_uuid)) + f_bytes(2, o[:playlist])))
  puts "#{o[:pro]}: Announcements now also triggers \"#{o[:playlist]}\""
end

if PE.kids(cd.children, 'actions').any? { |a| PE.get(a.children, 'type') == 5 && PE.get(PE.dig(a.children, 'clear'), 'target_layer') == 1 }
  puts "#{o[:pro]}: countdown slide already clears audio"
else
  # Clear(5){ target_layer(2) = AUDIO(1) }, placed first so it runs before the countdown video starts.
  add_action.call(cd, f_bytes(1, f_bytes(1, new_uuid)) + f_varint(6, 1) + f_varint(9, 5) + f_bytes(26, f_varint(2, 1)), first: true)
  puts "#{o[:pro]}: countdown slide now clears audio first"
end

unless o[:dry]
  FileUtils.mkdir_p(backup)
  FileUtils.cp(audio_path, File.join(backup, 'Audio'))
  FileUtils.cp(pro_path, backup)
end
b1 = PS.save!(schema, audio_path, 'rv.data.PlaylistDocument', audio_orig, adoc, o[:dry])
b2 = pro_changed ? PS.save!(schema, pro_path, 'rv.data.Presentation', pro_orig, doc, o[:dry]) : nil
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Audio #{b1.join(' -> ')} bytes#{b2 ? ", #{File.basename(pro_path)} #{b2.join(' -> ')} bytes" : ''}"
puts "backup: #{backup}" unless o[:dry]
