# Adds every audio file in a folder to an audio bin playlist, instead of importing them by hand.
#
#   ruby audio_items.rb [--dry-run] [--ws WS] [--playlist "Pre-Service Worship"]
#                       [--dir "~/Music/ProPresenter Pre-Service Worship"] [--loop] [--sound]
#
# Creates the playlist if it's missing. Files already in it (same path) are skipped.
# --loop sorts the songs by name and makes each play into the next, the last back to the
# first (audio_loop.rb does that for Pre-Service Worship). --sound marks the items as sound
# effects, which play over the music instead of replacing it. Backs up the Audio file.
# Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require 'erb'
require_relative 'ppstyle'

o = { dry: false, loop: false, sound: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      playlist: 'Pre-Service Worship',
      dir: File.expand_path('~/Music/ProPresenter Pre-Service Worship') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--playlist' then o[:playlist] = ARGV.shift
  when '--dir' then o[:dir] = File.expand_path(ARGV.shift)
  when '--loop' then o[:loop] = true
  when '--sound' then o[:sound] = true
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

def f_double(num, v)
  PB.varint((num << 3) | 1) + [v].pack('E')
end

def uuid(num)
  f_bytes(num, f_bytes(1, SecureRandom.uuid.upcase))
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

# rv.data.URL for a file, relative to ~/Music when it lives there (like ProPresenter's own imports).
def url(path)
  abs = 'file://' + path.split('/').map { |s| ERB::Util.url_encode(s) }.join('/')
  music = File.expand_path('~/Music') + '/'
  local = path.start_with?(music) ? f_bytes(4, f_varint(1, 5) + f_bytes(2, path.delete_prefix(music))) : ''
  f_bytes(1, abs) + f_varint(3, 1) + local
end

def duration(path)
  d = `afinfo #{path.shellescape} 2>/dev/null`[/estimated duration: ([\d.]+)/, 1]
  d ? d.to_f : 0.0
end

# PlaylistItem{ cue{ actions{ media{ element{ audio } audio{} } } } }, shaped like the media bin's items.
def item_bytes(path, sound)
  name = File.basename(path, '.*')
  dur = duration(path)
  u = url(path)
  transport = f_double(1, 1.0) + f_double(3, dur) + f_varint(9, 1) + f_varint(10, 1) +
              f_double(11, dur) + f_varint(14, 1) + f_varint(15, 3)
  element = uuid(1) + f_bytes(2, u) + f_bytes(3, f_bytes(5, File.extname(path).delete('.'))) +
            f_bytes(4, f_bytes(1, f_double(1, 1.0)) + f_bytes(2, transport) + f_bytes(3, f_bytes(1, u)))
  action = uuid(1) + f_bytes(2, name) + f_varint(6, 1) + f_double(8, dur) + f_varint(9, 2) +
           f_bytes(20, f_bytes(5, element) + f_bytes(8, sound ? f_varint(4, 1) : '')) # audio_type SOUND(1)
  cue = uuid(1) + f_bytes(2, name) + f_varint(5, 1) + f_bytes(8, '') + f_bytes(10, action) + f_varint(12, 1)
  uuid(1) + f_bytes(2, name) + f_bytes(5, cue)
end

require 'shellwords'
PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
audio_path = File.join(o[:ws], 'Playlists', 'Audio')
orig = File.binread(audio_path)
doc = PB.decode(schema, orig, 'rv.data.PlaylistDocument', PB.new_stats)

pl = chain = nil
PE.each_node(doc) do |n, c|
  next if pl || !(n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:playlist])
  pl, chain = n, c
end
unless pl
  root_list = PE.dig(doc, 'root_node.playlists') or abort 'audio playlist document has no playlist list'
  pl = node_for(schema, 'rv.data.Playlist.PlaylistArray', 'playlists', uuid(1) + f_bytes(2, o[:playlist]) + f_bytes(13, ''))
  root_list.nodes << pl
  chain = [PE.kid(doc, 'root_node'), PE.kid(PE.dig(doc, 'root_node'), 'playlists')]
  puts "#{o[:playlist]}: playlist created"
end

list = PE.kid(pl.children, 'items')
unless list
  list = node_for(schema, 'rv.data.Playlist', 'items', '')
  pl.children.nodes << list
end
have = PE.kids(list.children, 'items').map do |it|
  PE.get(PE.dig(it.children, 'cue.actions.media.element.url'), 'absolute_string')
end

files = Dir[File.join(o[:dir], '*')].select { |f| f =~ /\.(mp3|m4a|wav|aiff?)\z/i }.sort
added = 0
files.each do |f|
  bytes = item_bytes(f, o[:sound])
  next if have.include?(PB.decode(schema, f_bytes(1, url(f)), 'rv.data.FileProperties', PB.new_stats).then { |d| PE.get(PE.dig(d, 'local_url'), 'absolute_string') })
  list.children.nodes << node_for(schema, 'rv.data.Playlist.PlaylistItems', 'items', bytes)
  added += 1
  puts "  + #{File.basename(f)} (#{duration(f).round}s)"
end
(chain + [pl, list]).each { |h| h.dirty = true }
puts "#{o[:playlist]}: #{added} added, #{files.size - added} already there"

if o[:loop]
  items = PE.kids(list.children, 'items')
  sorted = items.sort_by { |it| PE.get(it.children, 'name').downcase }
  items.map { |it| list.children.nodes.index(it) }.zip(sorted).each { |i, it| list.children.nodes[i] = it }
  sorted.each_with_index do |it, i|
    cn = PE.kid(it.children, 'cue') or next
    c = [*chain, pl, list, it, cn]
    PE.set(cn.children, 'completion_target_type', i == sorted.size - 1 ? 4 : 1, c) # NEXT, or FIRST to loop
    PE.set(cn.children, 'completion_action_type', 1, c)                           # after the last action ends
    PE.set(cn.children, 'completion_time', 0.0, c)
  end
  puts "#{o[:playlist]}: #{sorted.size} songs sorted, each plays into the next, last loops to first"
end

unless o[:dry]
  backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-audio-items", __dir__)
  FileUtils.mkdir_p(backup)
  FileUtils.cp(audio_path, File.join(backup, 'Audio'))
  puts "backup: #{backup}"
end
b = PS.save!(schema, audio_path, 'rv.data.PlaylistDocument', orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Audio #{b.join(' -> ')} bytes"
