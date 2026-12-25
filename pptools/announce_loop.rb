# Put a self-running announcement loop in front of a countdown presentation.
#
#   ruby announce_loop.rb [--dry-run] [--ws WS] [--pro "Pre-Service/Countdown.pro"]
#                         [--playlist "ProPresenter Announcements"] [--seconds 15]
#
# 1. Adds an "Announcements" slide as the first cue of --pro. It fires the same look and
#    lighting macros as the countdown slide, then triggers the --playlist media bin playlist.
#    Skipped if the presentation already has a cue that triggers that playlist.
# 2. Sets every item in that media playlist to go to the next item after --seconds
#    (the last item goes back to the first), so the loop runs until the countdown is taken.
#    Items are put in file-name order first.
#
# Backs up both files. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      pro: 'Pre-Service/Countdown.pro', playlist: 'ProPresenter Announcements', seconds: 15.0 }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--pro' then o[:pro] = ARGV.shift
  when '--playlist' then o[:playlist] = ARGV.shift
  when '--seconds' then o[:seconds] = ARGV.shift.to_f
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

# A length-delimited child node of `parent_type` built from encoded bytes.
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
backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-announce-loop", __dir__)

# --- the media playlist --------------------------------------------------------------
media_path = File.join(o[:ws], 'Playlists', 'Media')
media_orig = File.binread(media_path)
mdoc = PB.decode(schema, media_orig, 'rv.data.PlaylistDocument', PB.new_stats)
pl = nil
pl_chain = nil
PE.each_node(mdoc) do |n, chain|
  next if pl || !(n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:playlist])
  pl = n
  pl_chain = chain
end
abort "no media playlist \"#{o[:playlist]}\"" unless pl
pl_uuid = uuid_of(pl.children)
list = PE.dig(pl.children, 'items')
items = PE.kids(list, 'items')
abort "\"#{o[:playlist]}\" is empty" if items.empty?
# Play in file-name order ("01 …", "02 …"); a smart playlist lists files in the order it found them.
sorted = items.sort_by { |it| PE.get(it.children, 'name').downcase }
if sorted != items
  slots = items.map { |it| list.nodes.index(it) }
  slots.zip(sorted).each { |i, it| list.nodes[i] = it }
  ([pl] + pl_chain + [PE.kid(pl.children, 'items')]).each { |h| h.dirty = true }
  items = sorted
  puts "#{o[:playlist]}: items sorted by name"
end
items.each_with_index do |it, i|
  cn = PE.kid(it.children, 'cue') or next
  cue = cn.children
  chain = pl_chain + [pl, PE.kid(pl.children, 'items'), it, cn]
  PE.set(cue, 'completion_target_type', i == items.size - 1 ? 4 : 1, chain) # NEXT, or FIRST to loop
  PE.set(cue, 'completion_action_type', 3, chain)                           # AFTER_TIME
  PE.set(cue, 'completion_time', o[:seconds], chain)
end
puts "#{o[:playlist]}: #{items.size} items set to advance every #{o[:seconds]}s (last loops to first)"

# --- the countdown presentation -------------------------------------------------------
pro_path = File.join(o[:ws], 'Libraries', o[:pro])
pro_orig = File.binread(pro_path)
doc = PB.decode(schema, pro_orig, 'rv.data.Presentation', PB.new_stats)
cues = PE.kids(doc, 'cues')
already = cues.any? do |c|
  PE.kids(c.children, 'actions').any? { |a| PE.get(PE.dig(a.children, 'playlist_item.playlist_uuid'), 'string') == pl_uuid }
end
if already
  puts "#{o[:pro]}: already has a slide that triggers \"#{o[:playlist]}\"; left as is"
else
  first_id = PE.get(PE.kid(PE.kids(doc, 'cue_groups').first.children, 'cue_identifiers').children, 'string')
  first = cues.find { |c| uuid_of(c.children) == first_id }.children
  acts = PE.kids(first, 'actions').map(&:children)

  # The slide itself: the countdown slide's frame (size, background) with no text on it.
  slide = acts.find { |a| PE.get(a, 'type') == 11 } or abort 'countdown cue has no slide'
  sb = PB.decode(schema, PB.encode(slide), 'rv.data.Action', PB.new_stats)
  base = PE.dig(sb, 'slide.presentation.base_slide')
  base.nodes.reject! { |x| %w[elements element_build_order].include?(x.field&.name) }
  sb.nodes.reject! { |x| %w[uuid label].include?(x.field&.name) }
  base.nodes.reject! { |x| x.field&.name == 'uuid' }
  body = PB.encode(sb)
  base_bytes = PB.encode(base)
  # Rebuild: uuid(1), label(3){text(2)}, rest of the action with a fresh base_slide uuid.
  base_bytes += f_bytes(PB::Schema.instance.msg('rv.data.Slide').fields_by_name['uuid'].num, f_bytes(1, new_uuid))
  sb2 = PB.decode(schema, body, 'rv.data.Action', PB.new_stats)
  pres = PE.dig(sb2, 'slide.presentation')
  pres.nodes.reject! { |x| x.field&.name == 'base_slide' }
  pres_bytes = f_bytes(1, base_bytes) + PB.encode(pres)
  rest = sb2.nodes.reject { |x| x.field&.name == 'slide' }.map { |x| PB.encode(PB::Message.new('rv.data.Action', [x])) }.join
  slide_bytes = f_bytes(1, f_bytes(1, new_uuid)) + f_bytes(3, f_bytes(2, 'Announcements')) + rest + f_bytes(23, f_bytes(2, pres_bytes))

  # Same look and lighting as the countdown (its "Countdown" lighting cue stays on the countdown).
  macro_bytes = acts.select { |a| PE.get(a, 'type') == 23 }.reject do |a|
    PE.get(PE.dig(a, 'macro.identification'), 'parameter_name') == 'Countdown'
  end.map do |a|
    f_bytes(1, f_bytes(1, new_uuid)) + f_varint(6, 1) + f_varint(9, 23) + f_bytes(40, PB.encode(PE.dig(a, 'macro')))
  end

  # Trigger the media bin playlist: type 21, playlist_item(17){ playlist_uuid, playlist_name }.
  play_bytes = f_bytes(1, f_bytes(1, new_uuid)) + f_varint(6, 1) + f_varint(9, 21) +
               f_bytes(17, f_bytes(1, f_bytes(1, pl_uuid)) + f_bytes(2, o[:playlist]))

  cue_id = new_uuid
  cue_bytes = f_bytes(1, f_bytes(1, cue_id)) + f_bytes(2, 'Announcements') + f_varint(5, 1) + f_bytes(8, '') +
              ([slide_bytes] + macro_bytes + [play_bytes]).map { |b| f_bytes(10, b) }.join + f_varint(12, 1)
  group_bytes = f_bytes(1, f_bytes(1, f_bytes(1, new_uuid)) + f_bytes(4, '')) + f_bytes(2, f_bytes(1, cue_id))

  cue_node = node_for(schema, 'rv.data.Presentation', 'cues', cue_bytes)
  group_node = node_for(schema, 'rv.data.Presentation', 'cue_groups', group_bytes)
  doc.nodes.insert(doc.nodes.index(PE.kids(doc, 'cues').first), cue_node)
  doc.nodes.insert(doc.nodes.index(PE.kids(doc, 'cue_groups').first), group_node)
  names = macro_bytes.size
  puts "#{o[:pro]}: added \"Announcements\" slide first (#{names} macro(s) + trigger \"#{o[:playlist]}\")"
end

unless o[:dry]
  FileUtils.mkdir_p(backup)
  FileUtils.cp(media_path, File.join(backup, 'Media'))
  FileUtils.cp(pro_path, backup)
end
b1 = PS.save!(schema, media_path, 'rv.data.PlaylistDocument', media_orig, mdoc, o[:dry])
b2 = already ? nil : PS.save!(schema, pro_path, 'rv.data.Presentation', pro_orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Media #{b1.join(' -> ')} bytes#{b2 ? ", #{File.basename(pro_path)} #{b2.join(' -> ')} bytes" : ''}"
puts "backup: #{backup}" unless o[:dry]
