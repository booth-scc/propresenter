# Add an organized media folder to the ProPresenter media bin: a group with one bin per
# subfolder, items labeled by file name. Defaults to Sunday Screens.
#
#   ruby ss_bin.rb [--dry-run] [--ws WS] [--template "Media bin item name"]
#                  [--src "Folder in Documents/ProPresenter Media"] [--group "Bin group name"]
#
# Re-running adds only files not already in the group. New items are modeled on an existing
# background item so playback settings match. Quit ProPresenter before a real run.
require 'securerandom'
require_relative 'ppedit'
require_relative 'mp4info'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      template: 'Paint Sweeps Burn - Slow - HD 1080', group: nil, src: 'Sunday Screens' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--template' then o[:template] = ARGV.shift
  when '--src' then o[:src] = ARGV.shift
  when '--group' then o[:group] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
o[:group] ||= o[:src]

DOCS = File.expand_path('~/Documents')
SRC = File.join(DOCS, 'ProPresenter Media', o[:src])
abort "no folder #{SRC}" unless File.directory?(SRC)
VIDEO = '*.{mp4,mov,m4v}'.freeze

# Natural order: Look number first, then numbers within the name ("Aerials 2" before "Aerials 10").
def natural_key(f)
  [f[/Look (\d+)/, 1].to_i, File.basename(f).split(/(\d+)/).map { |p| p =~ /\A\d+\z/ ? p.to_i : p }]
end
ROOT_USER_DOCUMENTS = 3

def pct_encode(s)
  s.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |c| format('%%%02X', c.ord) }
end

def file_url(abs)
  'file://' + abs.split('/').map { |seg| pct_encode(seg) }.join('/')
end

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

# Direct-child path lookup: "cue.actions.media" -> [node, message, chain of nodes]
def at(msg, path, chain = [])
  node = nil
  path.split('.').each do |name|
    node = PE.kid(msg, name) or raise "template has no #{path} (stopped at #{name})"
    chain += [node]
    msg = node.children
  end
  [node, msg, chain]
end

def set_url(url_msg, chain, abs, rel)
  PE.set(url_msg, 'absolute_string', file_url(abs), chain)
  PE.set(url_msg, 'platform', 1, chain)
  ln, lm = PE.ensure_msg(url_msg, 'local', chain)
  PE.set(lm, 'root', ROOT_USER_DOCUMENTS, chain + [ln])
  PE.set(lm, 'path', rel, chain + [ln])
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
path = File.join(o[:ws], 'Playlists', 'Media')
orig = File.binread(path)
doc = PB.decode(schema, orig, 'rv.data.PlaylistDocument', PB.new_stats)

root_n, root, = at(doc, 'root_node')
arr_n, arr, = at(root, 'playlists')

template = nil
PE.each_node(doc) do |n, _|
  next unless n.children && n.field&.type == 'rv.data.PlaylistItem' && PE.get(n.children, 'name') == o[:template]
  template ||= n
end
abort "template item not found: #{o[:template]}" unless template

# Build one item from the template.
def make_item(schema, template, label, abs, rel, info)
  item = PB.decode(schema, template.payload.byteslice(PB.read_varint(template.payload, 0)[1]..), 'rv.data.PlaylistItem', PB.new_stats)
  holder = PB::Node.new(0, 2, '', '', '')
  # fresh IDs everywhere
  PE.each_node(item) do |n, chain|
    next unless n.children && n.field&.type == 'rv.data.UUID'
    PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n])
  end
  PE.set(item, 'name', label, [holder])
  _, cue, cc = at(item, 'cue')
  PE.set(cue, 'name', label, [holder] + cc)
  _, act, ac = at(cue, 'actions', [holder] + cc)
  PE.set(act, 'name', label, ac)
  PE.set(act, 'duration', info[:duration], ac)
  _, el, ec = at(act, 'media.element', ac)
  _, url, uc = at(el, 'url', ec)
  set_url(url, uc, abs, rel)
  _, meta, mc = at(el, 'metadata', ec)
  PE.set(meta, 'format', info[:codec] == 'avc1' ? 'h264' : info[:codec], mc)
  _, vid, vc = at(el, 'video', ec)
  _, ns, nc = at(vid, 'drawing.natural_size', vc)
  PE.set(ns, 'width', info[:width].to_f, nc)
  PE.set(ns, 'height', info[:height].to_f, nc)
  _, tr, tc = at(vid, 'transport', vc)
  PE.set(tr, 'out_point', info[:duration], tc)
  PE.set(tr, 'end_point', info[:duration], tc)
  _, vv, vvc = at(vid, 'video', vc)
  PE.set(vv, 'frame_rate', info[:fps], vvc)
  _, lu, luc = at(vid, 'file.local_url', vc)
  set_url(lu, luc, abs, rel)
  PB.encode(item)
end

def uuid_msg(num)
  f_bytes(num, f_bytes(1, SecureRandom.uuid.upcase))
end

def node_from(schema, num, field, type, bytes)
  tag = PB.varint((num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, type, PB.new_stats)
  n.dirty = true
  n
end

def group_refs(doc, group_name)
  refs = []
  PE.each_node(doc) do |n, chain|
    next unless n.field&.name == 'path'
    next unless chain.any? { |c| c.children && c.field&.type == 'rv.data.Playlist' && PE.get(c.children, 'name') == group_name }
    refs << PE.scalar(n)
  end
  refs
end

# Find the group, or create it: uuid(1), name(2), expanded(4).
group_n = PE.kids(arr, 'playlists').find { |p| PE.get(p.children, 'name') == o[:group] }
unless group_n
  bytes = uuid_msg(1) + f_bytes(2, o[:group]) + PB.varint((4 << 3) | 0) + PB.varint(1)
  group_n = node_from(schema, 1, schema.msg(arr.type).fields_by_name['playlists'], 'rv.data.Playlist', bytes)
  arr.nodes << group_n
end
gchain = [root_n, arr_n, group_n]
gl_n, gl = PE.ensure_msg(group_n.children, 'playlists', gchain)
before_refs = group_refs(doc, o[:group])
existing = before_refs.to_h { |r| [r, true] }

# Collections -> looks -> files, from the organized folder. Files already in the bin are skipped.
collections = Dir.children(SRC).reject { |c| c.start_with?('.') }.select { |c| File.directory?(File.join(SRC, c)) }.sort
abort "nothing in #{SRC}" if collections.empty?
count = 0
problems = []
collections.each do |coll|
  files = Dir.glob(File.join(SRC, coll, '**', VIDEO)).sort_by { |f| natural_key(f) }
  # Dir.glob hands back binary strings here; the stored paths are UTF-8 (the names have en dashes).
  fresh = files.reject { |f| existing[f.dup.force_encoding('UTF-8').sub("#{DOCS}/", '')] }
  next if fresh.empty?
  item_bytes = fresh.map do |f|
    info = MP4.info(f)
    if info.nil? || info[:duration].to_f <= 0
      problems << "#{f.sub("#{SRC}/", '')}: unreadable video"
      next
    end
    make_item(schema, template, File.basename(f, File.extname(f)), f, f.sub("#{DOCS}/", ''), info)
  end.compact
  count += item_bytes.size
  bin_n = PE.kids(gl, 'playlists').find { |p| PE.get(p.children, 'name') == coll }
  if bin_n
    its_n, its = PE.ensure_msg(bin_n.children, 'items', gchain + [gl_n, bin_n])
    fld = schema.msg(its.type).fields_by_name['items']
    item_bytes.each { |b| its.nodes << node_from(schema, 1, fld, 'rv.data.PlaylistItem', b) }
    (gchain + [gl_n, bin_n, its_n]).each { |x| x.dirty = true }
    puts format('  %-22s +%2d items (existing bin)', coll, item_bytes.size)
  else
    # Playlist: uuid(1), name(2), items(13){ items(1)* }; placed alphabetically among the bins.
    bytes = uuid_msg(1) + f_bytes(2, coll) + f_bytes(13, item_bytes.map { |b| f_bytes(1, b) }.join)
    bn = node_from(schema, 1, schema.msg(gl.type).fields_by_name['playlists'], 'rv.data.Playlist', bytes)
    idx = gl.nodes.index { |p| p.field&.name == 'playlists' && PE.get(p.children, 'name').to_s > coll } || gl.nodes.size
    gl.nodes.insert(idx, bn)
    (gchain + [gl_n]).each { |x| x.dirty = true }
    puts format('  %-22s %3d items (new bin)', coll, item_bytes.size)
  end
end
abort "problems:\n  #{problems.join("\n  ")}" unless problems.empty?
abort 'nothing new to add' if count.zero?

out = PB.encode(doc)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.PlaylistDocument', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
after_refs = group_refs(re, o[:group])
after_refs.each { |p| abort "verify failed: missing file #{p}" unless File.file?(File.join(DOCS, p)) }
expected = before_refs.size + count * 2
abort "verify failed: expected #{expected} file references, found #{after_refs.size}" unless after_refs.size == expected

bins = PE.kids(PE.dig(PE.kids(PE.dig(re, 'root_node.playlists'), 'playlists').find { |p| PE.get(p.children, 'name') == o[:group] }.children, 'playlists'), 'playlists').size
puts "#{o[:dry] ? 'DRY RUN: ' : ''}\"#{o[:group]}\": added #{count} items; now #{bins} bins, #{after_refs.size / 2} items; media bin file #{orig.bytesize} -> #{out.bytesize} bytes"
exit if o[:dry]
File.binwrite("#{path}.pptools-tmp", out)
File.rename("#{path}.pptools-tmp", path)
puts 'done'
