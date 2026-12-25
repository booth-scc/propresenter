# Swap the media on one cue of a presentation for a video, modeled on an existing video cue.
# The video is copied next to the presentation's other media (Documents/ProPresenter Media/...).
#
#   ruby cue_video.rb [--dry-run] [--ws WS] [--template "Library/File.pro"]
#                     [--media-dir "ProPresenter Media/Videos"]  (folder under Documents; default: next to the old video)
#                     --pro "Library/File.pro" --cue N --video /path/to/video.mp4
#
# Cue N is 1-based in the order the slides show (cue group order). Only the cue's media action changes; its slide,
# name and ID stay, so groups and arrangements still point at it. Quit ProPresenter first.
require 'fileutils'
require 'securerandom'
require_relative 'ppedit'
require_relative 'mp4info'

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
  when '--video' then o[:video] = File.expand_path(ARGV.shift)
  when %q(--media-dir) then o[:media_dir] = ARGV.shift.dup.force_encoding(%q(UTF-8))
  else abort "unknown option #{a}"
  end
end
abort 'usage: cue_video.rb [--dry-run] --pro LIB/FILE.pro --cue N --video FILE' unless o[:pro] && o[:cue].to_i.positive? && o[:video]
abort "no video #{o[:video]}" unless File.file?(o[:video])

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

# Template: the first media action in the template presentation that plays a video.
tpl = PB.decode(schema, File.binread(File.join(o[:ws], 'Libraries', o[:template])), 'rv.data.Presentation', PB.new_stats)
tpl_act = nil
PE.kids(tpl, 'cues').each do |c|
  tpl_act ||= PE.kids(c.children, 'actions').find { |a| PE.dig(a.children, 'media.element.video') }
end
abort "no video action in #{o[:template]}" unless tpl_act

info = MP4.info(o[:video]) or abort "cannot read #{o[:video]}"
abs = File.join(DOCS, o[:media_dir] || File.dirname(old_url), File.basename(o[:video]))
FileUtils.mkdir_p(File.dirname(abs)) unless o[:dry]
rel = abs.sub("#{DOCS}/", '')
codec = { 'avc1' => 'h264', 'hvc1' => 'hevc', 'hev1' => 'hevc' }.fetch(info[:codec], info[:codec])

act = PB.decode(schema, body(tpl_act), 'rv.data.Action', PB.new_stats)
holder = PB::Node.new(0, 2, '', '', '')
PE.each_node(act) do |n, chain|
  next unless n.children && n.field&.type == 'rv.data.UUID'
  PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n])
end
label = File.basename(o[:video], File.extname(o[:video]))
PE.set(act, 'name', label, [holder])
PE.set(act, 'duration', info[:duration], [holder])
_, el, ec = at(act, 'media.element', [holder])
_, url, uc = at(el, 'url', ec)
set_url(url, uc, abs, rel)
_, meta, mc = at(el, 'metadata', ec)
PE.set(meta, 'format', codec, mc)
_, vid, vc = at(el, 'video', ec)
_, ns, nc = at(vid, 'drawing.natural_size', vc)
PE.set(ns, 'width', info[:width].to_f, nc)
PE.set(ns, 'height', info[:height].to_f, nc)
_, tr, tc = at(vid, 'transport', vc)
PE.set(tr, 'out_point', info[:duration], tc)
PE.set(tr, 'end_point', info[:duration], tc)
_, vv, vvc = at(vid, 'video', vc)
PE.set(vv, 'frame_rate', info[:fps], vvc)
_, lu, luc = PE.dig(vid, 'file.local_url') ? at(vid, 'file.local_url', vc) : [nil, nil, nil]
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
abort 'verify failed: video not referenced' unless out.include?(pct_encode(File.basename(abs)).b)

puts "#{o[:dry] ? 'DRY RUN: ' : ''}cue #{o[:cue]} (#{PE.get(cue, 'name')}): #{File.basename(old_url)} -> #{File.basename(abs)} " \
     "(#{info[:width]}x#{info[:height]} #{codec}, #{info[:duration].round(1)}s)"
puts "video -> #{abs}"
exit if o[:dry]

FileUtils.cp(o[:video], abs) unless File.exist?(abs) && File.size(abs) == File.size(o[:video])
File.binwrite("#{pro_path}.pptools-tmp", out)
File.rename("#{pro_path}.pptools-tmp", pro_path)
puts 'done'
