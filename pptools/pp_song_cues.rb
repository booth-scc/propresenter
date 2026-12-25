# Program a song's dynamics: a "Song N.L" macro on the first slide of each group, plus an
# optional steady background video on the song's first slide.
#
#   ruby pp_song_cues.rb --song "Title" [--ws WS]                  print arrangement and cues
#   ruby pp_song_cues.rb [--dry-run] --song "Title" --num N --levels 1,1,2,...
#                        [--arrangement NAME] [--background "Media bin item name"]
#
# --levels gives one level (1-5) per arrangement step, in order. A group that appears more than
# once must get the same level each time, since its cue fires every time it plays. The macros
# ("Song N.1" ... "Song N.5", from the Macros config) send the MIDI notes that drive lighting
# and Resolume. Re-running replaces this song's earlier Song N.* cues and background.
# Backs up the presentation first. Quit ProPresenter before a real run.
require 'fileutils'
require 'securerandom'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--song', '--arrangement', '--background' then o[a[2..].to_sym] = ARGV.shift.dup.force_encoding('UTF-8')
  when '--num' then o[:num] = Integer(ARGV.shift)
  when '--levels' then o[:levels] = ARGV.shift.split(',').map { |x| Integer(x) }
  else abort "unknown option #{a}"
  end
end
abort 'need --song' unless o[:song]
program = o[:levels] || o[:num] || o[:background]
abort 'need --num and --levels' if program && !(o[:num] && o[:levels])

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
path = Dir.glob(File.join(o[:ws], 'Libraries', '*', "#{o[:song]}.pro")).first or abort "no presentation #{o[:song]}.pro"
orig = File.binread(path)
doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)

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

def node_from(schema, field, type, bytes)
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, type, PB.new_stats)
  n.dirty = true
  n
end

# Groups, their first slide's cue, and the chosen arrangement.
groups = PE.kids(doc, 'cue_groups').map do |cg|
  g = PE.dig(cg.children, 'group')
  [uuid_of(g), { name: PE.get(g, 'name'), first_cue: PE.get(PE.kid(cg.children, 'cue_identifiers')&.children, 'string') }]
end.to_h
arrs = PE.kids(doc, 'arrangements').map(&:children)
arr = o[:arrangement] ? arrs.find { |x| PE.get(x, 'name') == o[:arrangement] } : arrs.first
abort "no arrangement #{o[:arrangement] || '(none)'}" unless arr
steps = PE.kids(arr, 'group_identifiers').map { |n| PE.get(n.children, 'string') }
cues = PE.kids(doc, 'cues').map { |n| [uuid_of(n.children), n] }.to_h

def macro_name(act)
  PE.get(PE.dig(act, 'macro.identification'), 'parameter_name')
end

unless program
  puts "#{o[:song]} - arrangement \"#{PE.get(arr, 'name')}\" (#{steps.size} steps)"
  steps.each_with_index do |gid, i|
    g = groups[gid]
    acts = PE.kids(cues[g[:first_cue]].children, 'actions').map(&:children)
    tags = acts.map { |a| PE.get(a, 'type') == 23 ? macro_name(a) : (PE.get(a, 'type') == 2 ? 'background' : nil) }.compact
    puts format('  %2d. %-12s %s %s', i + 1, g[:name], gid[0, 8], tags.join(', '))
  end
  exit
end

abort "--levels has #{o[:levels].size} entries; arrangement has #{steps.size} steps" unless o[:levels].size == steps.size
abort 'levels must be 1-5' unless o[:levels].all? { |l| (1..5).cover?(l) }
level_of = {}
steps.each_with_index do |gid, i|
  if level_of[gid] && level_of[gid] != o[:levels][i]
    abort "#{groups[gid][:name]} (#{gid[0, 8]}) plays more than once with different levels (#{level_of[gid]} and #{o[:levels][i]}); it can only have one"
  end
  level_of[gid] = o[:levels][i]
end
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

# Macros "Song N.1".."Song N.5" and the collection that holds each.
mdoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Configuration', 'Macros')), 'rv.data.MacrosDocument', PB.new_stats)
colls = PE.kids(mdoc, 'macro_collections').map(&:children)
macros = (1..5).map do |l|
  name = "Song #{o[:num]}.#{l}"
  m = PE.kids(mdoc, 'macros').map(&:children).find { |x| PE.get(x, 'name') == name } or abort "no macro #{name}"
  id = uuid_of(m)
  c = colls.find { |x| PE.kids(x, 'items').any? { |it| PE.get(PE.dig(it.children, 'macro_id'), 'string') == id } }
  [l, { name: name, uuid: id, coll: c && [uuid_of(c), PE.get(c, 'name')] }]
end.to_h

def macro_action(m)
  ident = f_bytes(1, f_bytes(1, m[:uuid])) + f_bytes(2, m[:name])
  ident += f_bytes(3, f_bytes(1, f_bytes(1, m[:coll][0])) + f_bytes(2, m[:coll][1])) if m[:coll]
  f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_varint(6, 1) + f_varint(9, 23) + f_bytes(40, f_bytes(1, ident))
end

# Background: the media action of a media bin item, with fresh IDs.
bg_bytes = nil
if o[:background]
  bin = PB.decode(schema, File.binread(File.join(o[:ws], 'Playlists', 'Media')), 'rv.data.PlaylistDocument', PB.new_stats)
  item = nil
  PE.each_node(bin) { |n, _| item ||= n if n.children && n.field&.type == 'rv.data.PlaylistItem' && PE.get(n.children, 'name') == o[:background] }
  abort "no media bin item #{o[:background]}" unless item
  act_n = PE.kid(PE.dig(item.children, 'cue'), 'actions') or abort 'bin item has no action'
  act = PB.decode(schema, PB.encode(act_n.children), 'rv.data.Action', PB.new_stats)
  abort 'bin item is not a background media action' unless PE.get(act, 'type') == 2 && PE.get(PE.dig(act, 'media'), 'layer_type').zero?
  holder = PB::Node.new(0, 2, '', '', '')
  PE.each_node(act) do |n, chain|
    PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n]) if n.children && n.field&.type == 'rv.data.UUID'
  end
  bg_bytes = PB.encode(act)
end

afield = schema.msg('rv.data.Cue').fields_by_name['actions']
song_macro = /\ASong #{o[:num]}\.\d\z/
first_cue = groups[steps.first][:first_cue]
removed = 0
cues.each_value do |cn|
  cue = cn.children
  PE.kids(cue, 'actions').each do |an|
    a = an.children
    drop = (PE.get(a, 'type') == 23 && macro_name(a) =~ song_macro) ||
           (bg_bytes && uuid_of(cue) == first_cue && PE.get(a, 'type') == 2 && PE.get(PE.dig(a, 'media'), 'layer_type').zero?)
    next unless drop
    cue.nodes.delete(an)
    cn.dirty = true
    removed += 1
  end
end

level_of.each do |gid, l|
  cn = cues[groups[gid][:first_cue]]
  cn.children.nodes << node_from(schema, afield, 'rv.data.Action', macro_action(macros[l]))
  cn.dirty = true
end
if bg_bytes
  cn = cues[first_cue]
  cn.children.nodes << node_from(schema, afield, 'rv.data.Action', bg_bytes)
  cn.dirty = true
end

steps.each_with_index { |gid, i| puts format('  %2d. %-12s -> %s', i + 1, groups[gid][:name], macros[o[:levels][i]][:name]) }
puts "  background on #{groups[steps.first][:name]}: #{o[:background]}" if bg_bytes
unless o[:dry]
  dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-song-cues", __dir__)
  FileUtils.mkdir_p(dir)
  FileUtils.cp(path, dir)
  puts "backup: #{dir}"
end
before, after = PS.save!(schema, path, 'rv.data.Presentation', orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{level_of.size} group cues, #{removed} old actions replaced; #{File.basename(path)} #{before} -> #{after} bytes"
