# Build a ProPresenter presentation from a folder of exported slide images (Slide1.PNG ...),
# one full-screen image cue per slide, modeled on an existing image cue.
#
#   ruby sermon_slides.rb [--dry-run] [--ws WS] [--library Message] [--template "Library/File.pro"]
#                         --src "/path/to/slide folder" --name "Presentation Name"
#                         [--group Sermon] [--media-dir Sermons]
#
# Images are copied to Documents/ProPresenter Media/<media-dir>/<name>/ so the show never depends on
# OneDrive having the files downloaded. Refuses to overwrite an existing presentation or folder.
require 'fileutils'
require 'open3'
require 'securerandom'
require_relative 'ppedit'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      library: 'Message', group: 'Sermon', media_dir: 'Sermons', template: 'Service Elements/Announcements.pro' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--library' then o[:library] = ARGV.shift
  when '--template' then o[:template] = ARGV.shift
  when '--src' then o[:src] = ARGV.shift
  when '--name' then o[:name] = ARGV.shift
  when '--group' then o[:group] = ARGV.shift
  when '--media-dir' then o[:media_dir] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'usage: sermon_slides.rb [--dry-run] --src FOLDER --name NAME' unless o[:src] && o[:name]
abort "no folder #{o[:src]}" unless File.directory?(o[:src])

DOCS = File.expand_path('~/Documents')
ROOT_USER_DOCUMENTS = 3
dest_dir = File.join(DOCS, 'ProPresenter Media', o[:media_dir], o[:name])
pro_path = File.join(o[:ws], 'Libraries', o[:library], "#{o[:name]}.pro")
abort "already exists: #{pro_path}" if File.exist?(pro_path)
abort "already exists: #{dest_dir}" if File.exist?(dest_dir)

slides = Dir.children(o[:src]).select { |f| f =~ /\ASlide(\d+)\.(png|jpe?g)\z/i }.sort_by { |f| f[/\d+/].to_i }
abort "no Slide#.PNG files in #{o[:src]}" if slides.empty?
nums = slides.map { |f| f[/\d+/].to_i }
abort "slide numbers not 1..#{slides.size}: gaps or duplicates" unless nums == (1..slides.size).to_a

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

def image_size(path)
  out, st = Open3.capture2('sips', '-g', 'pixelWidth', '-g', 'pixelHeight', path)
  abort "cannot read image #{path}" unless st.success?
  [out[/pixelWidth: (\d+)/, 1].to_f, out[/pixelHeight: (\d+)/, 1].to_f]
end

def node_from(schema, field, bytes)
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, field.type, PB.new_stats)
  n.dirty = true
  n
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
tpl_path = File.join(o[:ws], 'Libraries', o[:template])
doc = PB.decode(schema, File.binread(tpl_path), 'rv.data.Presentation', PB.new_stats)

# Template cue: the first cue whose media action holds an image.
tpl_cue = PE.kids(doc, 'cues').find do |c|
  PE.kids(c.children, 'actions').any? { |a| PE.dig(a.children, 'media.element.image') }
end
abort "no image cue in #{o[:template]}" unless tpl_cue
tpl_bytes = tpl_cue.payload.byteslice(PB.read_varint(tpl_cue.payload, 0)[1]..)

holder = PB::Node.new(0, 2, '', '', '')
cue_ids = []
cue_bytes = slides.each_with_index.map do |file, i|
  label = "Slide #{i + 1}"
  abs = File.join(dest_dir, file)
  rel = abs.sub("#{DOCS}/", '')
  w, h = image_size(File.join(o[:src], file))
  cue = PB.decode(schema, tpl_bytes, 'rv.data.Cue', PB.new_stats)
  PE.each_node(cue) do |n, chain|
    next unless n.children && n.field&.type == 'rv.data.UUID'
    PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n])
  end
  cue_ids << PE.get(PE.dig(cue, 'uuid'), 'string')
  PE.set(cue, 'name', label, [holder])
  acts = PE.kids(cue, 'actions')
  slide_act = acts.find { |a| PE.dig(a.children, 'slide') } or abort 'template cue has no slide action'
  media_act = acts.find { |a| PE.dig(a.children, 'media.element.image') }
  _, lab, lc = at(slide_act.children, 'label', [holder, slide_act])
  PE.set(lab, 'text', label, lc)
  ac = [holder, media_act]
  PE.set(media_act.children, 'name', label, ac)
  _, el, ec = at(media_act.children, 'media.element', ac)
  _, url, uc = at(el, 'url', ec)
  set_url(url, uc, abs, rel)
  _, meta, mc = at(el, 'metadata', ec)
  PE.set(meta, 'format', File.extname(file).delete('.').upcase, mc)
  _, ns, nc = at(el, 'image.drawing.natural_size', ec)
  PE.set(ns, 'width', w, nc)
  PE.set(ns, 'height', h, nc)
  _, lu, luc = at(el, 'image.file.local_url', ec)
  set_url(lu, luc, abs, rel)
  PB.encode(cue)
end

# Replace the template's cues and groups: one --group holding every slide, in order.
doc.nodes.reject! { |n| %w[cues cue_groups].include?(n.field&.name) }
pres = schema.msg('rv.data.Presentation')
group = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_bytes(2, o[:group])
cg = f_bytes(1, group) + cue_ids.map { |id| f_bytes(2, f_bytes(1, id)) }.join
PE.insert_in_order(doc, node_from(schema, pres.fields_by_name['cue_groups'], cg))
cue_bytes.each { |b| PE.insert_in_order(doc, node_from(schema, pres.fields_by_name['cues'], b)) }
PE.set(PE.dig(doc, 'uuid'), 'string', SecureRandom.uuid.upcase, [PE.kid(doc, 'uuid')])
PE.set(doc, 'name', o[:name], [])

out = PB.encode(doc)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.Presentation', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
abort 'verify failed: cue count' unless PE.kids(re, 'cues').size == slides.size
slides.each { |f| abort "verify failed: #{f} not referenced" unless out.include?(pct_encode(f).b) }

puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{slides.size} slides -> Libraries/#{o[:library]}/#{o[:name]}.pro (#{out.bytesize} bytes)"
puts "images -> #{dest_dir}"
exit if o[:dry]

FileUtils.mkdir_p(dest_dir)
slides.each { |f| FileUtils.cp(File.join(o[:src], f), File.join(dest_dir, f)) }
File.binwrite("#{pro_path}.pptools-tmp", out)
File.rename("#{pro_path}.pptools-tmp", pro_path)
puts 'done'
