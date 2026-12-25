# Move presentations between libraries and rewrite every playlist reference to them.
#
#   ruby move.rb [--dry-run] [--ws WORKSPACE] FROM_LIB TO_LIB [--all | "Name.pro" ...]
#
# Quit ProPresenter before a real run: it rewrites files it has open.
require 'fileutils'
require_relative 'pbcodec'

opts = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
args = []
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then opts[:dry] = true
  when '--ws' then opts[:ws] = File.expand_path(ARGV.shift)
  else args << a
  end
end
from, to, *names = args
abort 'usage: move.rb [--dry-run] [--ws WS] FROM_LIB TO_LIB [--all | NAME.pro ...]' if from.nil? || to.nil? || names.empty?

lib_dir = File.join(opts[:ws], 'Libraries')
src_dir = File.join(lib_dir, from)
dst_dir = File.join(lib_dir, to)
abort "no library #{from}" unless Dir.exist?(src_dir)
abort "no library #{to}" unless Dir.exist?(dst_dir)
names = Dir.children(src_dir).grep(/\.pro\z/).sort if names == ['--all']
names.each do |n|
  abort "missing: #{from}/#{n}" unless File.file?(File.join(src_dir, n))
  abort "already exists: #{to}/#{n}" if File.exist?(File.join(dst_dir, n))
end
def pct_decode(s)
  s.b.gsub(/%([0-9A-Fa-f]{2})/n) { Regexp.last_match(1).hex.chr }.force_encoding('UTF-8')
end

# macOS file names and stored paths may differ in Unicode form (e.g. accented letters).
def nfc(s)
  s.dup.force_encoding('UTF-8').unicode_normalize(:nfc)
end

moving = names.map { |n| [nfc(n), n] }.to_h

def pct_encode(s)
  s.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |c| format('%%%02X', c.ord) }
end

def str_of(node)
  _, b = PB.read_varint(node.payload, 0)
  node.payload.byteslice(b, node.payload.bytesize - b).force_encoding('UTF-8')
end

def set_str(node, value, ancestors)
  v = value.b
  node.payload = PB.varint(v.bytesize) + v
  node.dirty = true
  ancestors.each { |a| a.dirty = true }
end

schema = PB::Schema.new(File.join(__dir__, 'proto'))
pl_path = File.join(opts[:ws], 'Playlists', 'Library')
orig = File.binread(pl_path)
doc = PB.decode(schema, orig, 'rv.data.PlaylistDocument', PB.new_stats)

abs_re = %r{/Libraries/([^/]+)/([^/]+)\z}
rel_re = %r{(\A|/)Libraries/([^/]+)/([^/]+)\z}
changed = Hash.new(0)

walk = lambda do |msg, anc|
  msg.nodes.each do |n|
    if n.children
      walk.call(n.children, anc + [n])
      next
    end
    next unless n.field && n.field.type == 'string'
    name = n.field.name
    parent = anc.last
    next unless parent
    if name == 'absolute_string' && (m = abs_re.match(str_of(n)))
      lib, file = nfc(pct_decode(m[1])), nfc(pct_decode(m[2]))
      next unless lib == nfc(from) && moving[file]
      set_str(n, str_of(n).sub(abs_re, "/Libraries/#{pct_encode(to)}/#{m[2]}"), anc)
      changed[moving[file]] += 1
    elsif name == 'path' && parent.field&.name == 'local' && (m = rel_re.match(str_of(n)))
      next unless nfc(m[2]) == nfc(from) && moving[nfc(m[3])]
      set_str(n, str_of(n).sub(rel_re, "#{m[1]}Libraries/#{to}/#{m[3]}"), anc)
      changed[moving[nfc(m[3])]] += 1
    end
  end
end
walk.call(doc, [])

out = PB.encode(doc)
# Verify: new file decodes cleanly, rebuilds exactly, and no reference still points at a moved file.
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.PlaylistDocument', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
leftover = names.select do |n|
  [n, nfc(n), nfc(n).unicode_normalize(:nfd)].any? do |v|
    out.include?("Libraries/#{from}/#{v}".b) || out.include?("Libraries/#{pct_encode(from)}/#{pct_encode(v)}".b)
  end
end
abort "verify failed: stale references to #{leftover.join(', ')}" unless leftover.empty?

puts "#{opts[:dry] ? 'DRY RUN: ' : ''}#{from} -> #{to}: #{names.size} presentations, #{changed.values.sum} playlist references"
names.each { |n| puts "  #{n.sub(/\.pro\z/, '')}  (#{changed[n]} refs)" }
puts "playlist file: #{orig.bytesize} -> #{out.bytesize} bytes"
exit if opts[:dry]

tmp = "#{pl_path}.pptools-tmp"
File.binwrite(tmp, out)
names.each { |n| File.rename(File.join(src_dir, n), File.join(dst_dir, n)) }
File.rename(tmp, pl_path)
puts 'done'
