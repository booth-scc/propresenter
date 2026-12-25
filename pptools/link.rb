# Link Planning Center placeholders in a playlist to library presentations.
#
#   ruby link.rb [--dry-run] [--replace] [--ws WORKSPACE] --playlist "Playlist Name" "Item Name=Library/File.pro" ...
#
# Quit ProPresenter before a real run: it rewrites files it has open.
require 'securerandom'
require_relative 'pbcodec'

opts = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
pairs = []
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then opts[:dry] = true
  when '--replace' then opts[:replace] = true
  when '--ws' then opts[:ws] = File.expand_path(ARGV.shift)
  when '--playlist' then opts[:playlist] = ARGV.shift
  else
    item, rel = a.split('=', 2)
    abort "bad pair: #{a}" unless item && rel
    pairs << [item, rel]
  end
end
abort 'usage: link.rb [--dry-run] [--ws WS] --playlist NAME "Item=Library/File.pro" ...' if opts[:playlist].nil? || pairs.empty?

def pct_encode(s)
  s.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |c| format('%%%02X', c.ord) }
end

def file_url(abs)
  'file://' + abs.split('/').map { |seg| pct_encode(seg) }.join('/')
end

def str_of(node)
  _, b = PB.read_varint(node.payload, 0)
  node.payload.byteslice(b, node.payload.bytesize - b).force_encoding('UTF-8')
end

# Minimal encoders for building a new message.
def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def f_varint(num, v)
  PB.varint(num << 3) + PB.varint(v)
end

ROOT_SHOW = 10
PLATFORM_MACOS = 1

def linked_data_bytes(name, ws, rel)
  url = f_bytes(1, file_url(File.join(ws, 'Libraries', rel))) +
        f_varint(3, PLATFORM_MACOS) +
        f_bytes(4, f_varint(1, ROOT_SHOW) + f_bytes(2, "Libraries/#{rel}"))
  f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) +
    f_bytes(2, name) +
    f_bytes(4, f_bytes(1, url))
end

schema = PB::Schema.new(File.join(__dir__, 'proto'))
pl_path = File.join(opts[:ws], 'Playlists', 'Library')
orig = File.binread(pl_path)
doc = PB.decode(schema, orig, 'rv.data.PlaylistDocument', PB.new_stats)

# Self-test: our URL for an already-linked file must match what ProPresenter wrote.
written = []
grab = lambda do |msg|
  msg.nodes.each do |n|
    if n.children then grab.call(n.children)
    elsif n.field&.name == 'absolute_string' then written << str_of(n)
    end
  end
end
grab.call(doc)
samples = written.select { |u| u =~ %r{\Afile:///Users/.*/Libraries/[^/]+/[^/]+\.pro\z} }
abort 'self-test: no ProPresenter-written links to compare' if samples.empty?
samples.each do |u|
  path = u.sub('file://', '').b.gsub(/%([0-9A-Fa-f]{2})/n) { Regexp.last_match(1).hex.chr }.force_encoding('UTF-8')
  abort "self-test failed: URL format\n  want #{u}\n  got  #{file_url(path)}" unless file_url(path) == u
end

# Find the playlist node by name.
target = nil
find_pl = lambda do |msg, anc|
  msg.nodes.each do |n|
    next unless n.children
    if n.field.type == 'rv.data.Playlist'
      nm = n.children.nodes.find { |c| c.field&.name == 'name' }
      if nm && str_of(nm) == opts[:playlist]
        abort "two playlists named #{opts[:playlist]}" if target
        target = [n, anc + [n]]
      end
    end
    find_pl.call(n.children, anc + [n])
  end
end
find_pl.call(doc, [])
abort "no playlist named #{opts[:playlist]}" unless target

# Collect top-level playlist items (not the linked_data copies nested inside them).
items = []
find_items = lambda do |msg, anc|
  msg.nodes.each do |n|
    next unless n.children
    if n.field.type == 'rv.data.PlaylistItem' && n.field.name != 'linked_data'
      items << [n, anc + [n]]
      next
    end
    find_items.call(n.children, anc + [n])
  end
end
find_items.call(target[0].children, target[1])

pairs.each do |item_name, rel|
  abs = File.join(opts[:ws], 'Libraries', rel)
  abort "no file: Libraries/#{rel}" unless File.file?(abs)
  hits = items.select { |n, _| (nm = n.children.nodes.find { |c| c.field&.name == 'name' }) && str_of(nm) == item_name }
  abort "item not found or not unique: #{item_name} (#{hits.size})" unless hits.size == 1
  node, anc = hits.first
  pc = node.children.nodes.find { |c| c.field&.name == 'planning_center' }
  abort "#{item_name}: not a Planning Center item" unless pc
  old = pc.children.nodes.select { |c| c.field&.name == 'linked_data' }
  abort "#{item_name}: already linked (use --replace)" if old.any? && !opts[:replace]
  old.each { |c| pc.children.nodes.delete(c) }
  pres_name = File.basename(rel, '.pro')
  bytes = linked_data_bytes(pres_name, opts[:ws], rel)
  tag = PB.varint((2 << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  ld = PB::Node.new(2, 2, tag, payload, tag + payload)
  ld.field = schema.msg(pc.field.type).fields_by_name['linked_data']
  ld.children = PB.decode(schema, bytes, ld.field.type, PB.new_stats)
  pc.children.nodes << ld
  (anc + [pc]).each { |a| a.dirty = true }
  puts "  #{item_name}  ->  #{rel}"
end

out = PB.encode(doc)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.PlaylistDocument', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
pairs.each { |_, rel| abort "verify failed: #{rel} missing" unless out.include?("Libraries/#{rel}".b) }

puts "#{opts[:dry] ? 'DRY RUN: ' : ''}#{pairs.size} items linked in \"#{opts[:playlist]}\"; playlist file #{orig.bytesize} -> #{out.bytesize} bytes"
exit if opts[:dry]

tmp = "#{pl_path}.pptools-tmp"
File.binwrite(tmp, out)
File.rename(tmp, pl_path)
puts 'done'
