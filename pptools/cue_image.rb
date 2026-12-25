# Swap the media on one cue for a still image, with fresh IDs (so ProPresenter rebuilds its thumbnail).
# Works whether the cue currently holds a video or an image. Modeled on an existing image cue.
#
#   ruby cue_image.rb [--dry-run] [--ws WS] [--template "Library/File.pro"] [--media-dir "ProPresenter Media/..."]
#                     --pro "Library/File.pro" --cue N --image /path/to/image.png
#
# Cue N is 1-based in display order. Only the media action changes. Backs up the .pro. Quit ProPresenter first.
require %q(fileutils)
require %q(open3)
require 'securerandom'
require_relative 'ppedit'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      template: 'Service Elements/Announcements.pro' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--template' then o[:template] = ARGV.shift
  when '--pro' then o[:pro] = ARGV.shift
  when '--cue' then o[:cue] = ARGV.shift.to_i
  when '--image' then o[:img] = File.expand_path(ARGV.shift)
  when %q(--media-dir) then o[:media_dir] = ARGV.shift.dup.force_encoding(%q(UTF-8))
  else abort "unknown option #{a}"
  end
end
abort 'usage: cue_image.rb [--dry-run] --pro LIB/FILE.pro --cue N --image FILE' unless o[:pro] && o[:cue].to_i.positive? && o[:img]
abort "no image #{o[:img]}" unless File.file?(o[:img])
abort 'ProPresenter is running: quit it first' if !o[:dry] && system('pgrep', '-xq', 'ProPresenter')
o[:pro] = o[:pro].dup.force_encoding('UTF-8')

DOCS = File.expand_path('~/Documents')
ROOT_USER_DOCUMENTS = 3

def pct_encode(s)
  s.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |c| format('%%%02X', c.ord) }
end

def file_url(abs)
  'file://' + abs.split('/').map { |seg| pct_encode(seg) }.join('/')
end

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

def body(node)
  node.payload.byteslice(PB.read_varint(node.payload, 0)[1]..)
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
pro_path = File.join(o[:ws], 'Libraries', o[:pro])
orig = File.binread(pro_path)
doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)
# Display order comes from the cue groups; ProPresenter may store the cues themselves in any order.
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
want = order[o[:cue] - 1] or abort "no cue #{o[:cue]}"
cue_n = PE.kids(doc, 'cues').find { |c| PE.get(PE.dig(c.children, 'uuid'), 'string') == want } or abort "cue #{want} missing"
cue = cue_n.children
old_i = cue.nodes.index { |n| n.field&.name == 'actions' && PE.dig(n.children, 'media.element') } or abort "cue #{o[:cue]} has no media"
old_url = PE.get(PE.dig(cue.nodes[old_i].children, 'media.element.url.local'), 'path')
abort "cue #{o[:cue]} media is not under Documents (#{old_url})" if old_url.empty?

tpl = PB.decode(schema, File.binread(File.join(o[:ws], 'Libraries', o[:template])), 'rv.data.Presentation', PB.new_stats)
tpl_act = nil
PE.kids(tpl, 'cues').each do |c|
  tpl_act ||= PE.kids(c.children, 'actions').find { |a| PE.dig(a.children, 'media.element.image') }
end
abort "no image action in #{o[:template]}" unless tpl_act

out_s, = Open3.capture2('sips', '-g', 'pixelWidth', '-g', 'pixelHeight', o[:img])
w = out_s[/pixelWidth: (\d+)/, 1].to_f
h = out_s[/pixelHeight: (\d+)/, 1].to_f
abort "cannot read image #{o[:img]}" unless w.positive?
abs = File.join(DOCS, o[:media_dir] || File.dirname(old_url), File.basename(o[:img]))
FileUtils.mkdir_p(File.dirname(abs)) unless o[:dry]
rel = abs.sub("#{DOCS}/", '')

act = PB.decode(schema, body(tpl_act), 'rv.data.Action', PB.new_stats)
holder = PB::Node.new(0, 2, '', '', '')
PE.each_node(act) do |n, chain|
  next unless n.children && n.field&.type == 'rv.data.UUID'
  PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n])
end
label = File.basename(o[:img], File.extname(o[:img]))
PE.set(act, 'name', label, [holder])
_, el, ec = at(act, 'media.element', [holder])
_, url, uc = at(el, 'url', ec)
set_url(url, uc, abs, rel)
_, meta, mc = at(el, 'metadata', ec)
PE.set(meta, 'format', File.extname(abs).delete('.').upcase, mc)
_, ns, nc = at(el, 'image.drawing.natural_size', ec)
PE.set(ns, 'width', w, nc)
PE.set(ns, 'height', h, nc)
_, lu, luc = PE.dig(el, 'image.file.local_url') ? at(el, 'image.file.local_url', ec) : [nil, nil, nil]
set_url(lu, luc, abs, rel) if lu

old = cue.nodes[old_i]
bytes = PB.encode(act)
tag = old.tag_raw
payload = PB.varint(bytes.bytesize) + bytes
nn = PB::Node.new(old.num, 2, tag, payload, tag + payload)
nn.field = old.field
nn.children = PB.decode(schema, bytes, 'rv.data.Action', PB.new_stats)
nn.dirty = true
cue.nodes[old_i] = nn
cue_n.dirty = true

out = PB.encode(doc)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.Presentation', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
abort 'verify failed: cue count changed' unless PE.kids(re, 'cues').size == PE.kids(doc, 'cues').size
abort 'verify failed: image not referenced' unless out.include?(pct_encode(File.basename(abs)).b)

puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{o[:pro]} cue #{o[:cue]} (#{PE.get(cue, 'name')}): #{File.basename(old_url)} -> #{File.basename(abs)} (#{w.to_i}x#{h.to_i})"
exit if o[:dry]

bdir = File.join(__dir__, '..', 'backups', "#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-cue-image")
FileUtils.mkdir_p(bdir)
FileUtils.cp(pro_path, File.join(bdir, File.basename(pro_path)))
FileUtils.cp(o[:img], abs) unless File.exist?(abs) && FileUtils.compare_file(o[:img], abs)
File.binwrite("#{pro_path}.pptools-tmp", out)
File.rename("#{pro_path}.pptools-tmp", pro_path)
puts 'done'
