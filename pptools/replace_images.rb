# Replace the still images on a presentation's cues with a new list of images, in display order,
# keeping the presentation (UUID, playlist links) and every non-media action already on the kept cues.
#
#   ruby replace_images.rb [--dry-run] [--ws WS] --pro "Library/File.pro" --media-dir "Sermons/<name>"
#                          [--label-format "Slide %d"] [--keep-names N] IMAGE1 IMAGE2 ...
#
# Image i goes on cue i (cue order = cue group order). Cues past the existing count are cloned from the
# last existing cue with fresh UUIDs and only their slide + media actions (no macros). If every group
# holds one cue, each new cue gets its own group; otherwise new cues are appended to the last group.
# Refuses when the presentation has more cues than images. Images are copied to
# Documents/ProPresenter Media/<media-dir>/. Labels default to the image file name without extension;
# --keep-names N leaves the first N cues' names and labels alone. Backs up the .pro first. Quit PP first.
require 'fileutils'
require 'open3'
require 'securerandom'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      keep_names: 0, images: [], notes: {} }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--pro' then o[:pro] = ARGV.shift.dup.force_encoding('UTF-8')
  when '--media-dir' then o[:media_dir] = ARGV.shift.dup.force_encoding('UTF-8')
  when '--label-format' then o[:fmt] = ARGV.shift
  when '--keep-names' then o[:keep_names] = ARGV.shift.to_i
  when '--drop-extra' then o[:drop_extra] = true
  when '--labels' then o[:labels] = ARGV.shift.dup.force_encoding('UTF-8').split('|', -1) # one per image, in order
  when '--notes' # N=TEXT; "\n" in TEXT starts a new line, *line* makes it bold (all notes are bold anyway)
    k, v = ARGV.shift.dup.force_encoding('UTF-8').split('=', 2)
    o[:notes][k.to_i] = v.gsub('\n', "\n")
  when '--notes-size' then o[:notes_size] = ARGV.shift.to_i
  when /\A--/ then abort "unknown option #{a}"
  else o[:images] << File.expand_path(a.dup.force_encoding('UTF-8'))
  end
end
abort 'usage: replace_images.rb [--dry-run] --pro LIB/FILE.pro --media-dir DIR IMAGE...' unless o[:pro] && o[:media_dir] && o[:images].any?
o[:images].each { |f| abort "no image #{f}" unless File.file?(f) && File.size(f).positive? }
names = o[:images].map { |f| File.basename(f) }
abort 'duplicate image file names' unless names.uniq.size == names.size
abort 'ProPresenter is running: quit it first' if !o[:dry] && system('pgrep', '-xq', 'ProPresenter')

DOCS = File.expand_path('~/Documents')
ROOT_USER_DOCUMENTS = 3
dest_dir = File.join(DOCS, 'ProPresenter Media', o[:media_dir])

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
    node = PE.kid(msg, name) or raise "cue has no #{path} (stopped at #{name})"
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

def body(node)
  node.payload.byteslice(PB.read_varint(node.payload, 0)[1]..)
end

def media_act(cue)
  PE.kids(cue, 'actions').find { |a| PE.dig(a.children, 'media.element.image') }
end

# Point one cue (decoded message `cue`, reached through `chain`) at an image.
def retarget(cue, chain, img, abs, rel, label)
  ma = media_act(cue) or abort "cue #{PE.get(cue, 'name').inspect} has no image media action"
  w, h = image_size(img)
  if label
    PE.set(cue, 'name', label, chain)
    sa = PE.kids(cue, 'actions').find { |a| PE.dig(a.children, 'slide') }
    if sa
      ln, lm = PE.ensure_msg(sa.children, 'label', chain + [sa])
      PE.set(lm, 'text', label, chain + [sa, ln])
    end
    PE.set(ma.children, 'name', label, chain + [ma])
  end
  ac = chain + [ma]
  _, el, ec = at(ma.children, 'media.element', ac)
  _, url, uc = at(el, 'url', ec)
  set_url(url, uc, abs, rel)
  mn, meta = PE.ensure_msg(el, 'metadata', ec)
  PE.set(meta, 'format', File.extname(img).delete('.').upcase, ec + [mn])
  _, ns, nc = at(el, 'image.drawing.natural_size', ec)
  PE.set(ns, 'width', w, nc)
  PE.set(ns, 'height', h, nc)
  if PE.dig(el, 'image.file.local_url')
    _, lu, luc = at(el, 'image.file.local_url', ec)
    set_url(lu, luc, abs, rel)
  end
  # Fresh IDs for the media action and its element: ProPresenter caches thumbnails (and more) by these
  # IDs, so keeping the old ones shows the previous picture even though the file path changed.
  PE.each_node(ma.children) do |n, anc|
    next unless n.children && n.field&.type == 'rv.data.UUID'
    PE.set(n.children, 'string', SecureRandom.uuid.upcase, ac + anc + [n])
  end
end

def rtf_escape(s)
  s.each_char.map do |c|
    case c
    when '\\', '{', '}' then "\\#{c}"
    when "\n" then "\\\n"
    else c.ord > 127 ? format('\\uc0\\u%d ', c.ord) : c
    end
  end.join
end

# Slide notes as bold white Helvetica RTF (what the stage display's notes box shows).
def set_notes(cue, chain, text, size)
  sa = PE.kids(cue, 'actions').find { |a| PE.dig(a.children, 'slide.presentation') } or abort 'cue has no presentation slide for notes'
  _, ps, pc = at(sa.children, 'slide.presentation', chain + [sa])
  nn, nm = PE.ensure_msg(ps, 'notes', pc)
  rtf = "{\\rtf1\\ansi\\ansicpg1252\\cocoartf2908\n\\cocoatextscaling0\\cocoaplatform0{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica-Bold;}\n" \
        "{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n" \
        "\\pard\\tx560\\tx1120\\tx1680\\tx2240\\tx2800\\tx3360\\tx3920\\tx4480\\tx5040\\tx5600\\tx6160\\tx6720\\pardirnatural\\partightenfactor0\n\n" \
        "\\f0\\b\\fs#{size * 2} \\cf1 #{rtf_escape(text)}}"
  PE.set(nm, 'rtf_data', rtf, pc + [nn])
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
pres = schema.msg('rv.data.Presentation')
pro_path = File.join(o[:ws], 'Libraries', o[:pro])
abort "no presentation #{pro_path}" unless File.file?(pro_path)
orig = File.binread(pro_path)
doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)
doc_uuid = PE.get(PE.dig(doc, 'uuid'), 'string')

groups = PE.kids(doc, 'cue_groups')
order = groups.flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
by_id = PE.kids(doc, 'cues').to_h { |c| [PE.get(PE.dig(c.children, 'uuid'), 'string'), c] }
cues = order.map { |id| by_id[id] or abort "cue #{id} in a group but missing" }
if cues.size > o[:images].size
  abort "#{cues.size} cues but only #{o[:images].size} images: pass --drop-extra to remove the rest" unless o[:drop_extra]
  extra = cues[o[:images].size..]
  extra_ids = extra.map { |c| PE.get(PE.dig(c.children, 'uuid'), 'string') }
  doc.nodes.reject! { |n| extra.include?(n) }
  groups.each do |g|
    before = g.children.nodes.size
    g.children.nodes.reject! { |n| n.field&.name == 'cue_identifiers' && extra_ids.include?(PE.get(n.children, 'string')) }
    g.dirty = true if g.children.nodes.size != before
  end
  emptied = groups.select { |g| PE.kids(g.children, 'cue_identifiers').empty? }
  doc.nodes.reject! { |n| emptied.include?(n) }
  groups -= emptied
  cues = cues.first(o[:images].size)
  puts "dropping #{extra.size} cue(s): #{extra.map { |c| PE.get(c.children, 'name') }.join(', ')}"
end
abort 'presentation has no cues to clone' if cues.empty?
per_group = groups.size > 1 && groups.all? { |g| PE.kids(g.children, 'cue_identifiers').size == 1 }

rels = names.map { |n| File.join(dest_dir, n) }
label_for = lambda do |i|
  next nil if i < o[:keep_names]
  next o[:labels][i] if o[:labels]
  o[:fmt] ? format(o[:fmt], i + 1) : File.basename(names[i], '.*')
end

plan = []
# 1. Existing cues: swap their images in place.
cues.each_with_index do |c, i|
  retarget(c.children, [c], o[:images][i], rels[i], rels[i].sub("#{DOCS}/", ''), label_for.(i))
  plan << format('  cue %2d (kept)  %-40s <- %s', i + 1, (label_for.(i) || PE.get(c.children, 'name')), names[i])
end

# 2. Extra images: clone the last cue without its macros.
tpl_bytes = body(cues.last)
holder = PB::Node.new(0, 2, '', '', '')
new_ids = []
o[:images].each_with_index do |img, i|
  next if i < cues.size
  cue = PB.decode(schema, tpl_bytes, 'rv.data.Cue', PB.new_stats)
  cue.nodes.reject! do |n|
    n.field&.name == 'actions' && !(PE.dig(n.children, 'slide') || PE.dig(n.children, 'media.element.image'))
  end
  PE.each_node(cue) do |n, chain|
    next unless n.children && n.field&.type == 'rv.data.UUID'
    PE.set(n.children, 'string', SecureRandom.uuid.upcase, [holder] + chain + [n])
  end
  retarget(cue, [holder], img, rels[i], rels[i].sub("#{DOCS}/", ''), label_for.(i) || File.basename(names[i], '.*'))
  id = PE.get(PE.dig(cue, 'uuid'), 'string')
  new_ids << id
  PE.insert_in_order(doc, node_from(schema, pres.fields_by_name['cues'], PB.encode(cue)))
  plan << format('  cue %2d (new)   %-40s <- %s', i + 1, PE.get(cue, 'name'), names[i])
end

# Notes on cues (1-based display order).
o[:notes].each do |i, text|
  c = cues[i - 1] or abort "--notes #{i}: no such cue"
  set_notes(c.children, [c], text, o[:notes_size] || 72)
  plan << "  notes on cue #{i}: #{text.tr("\n", ' | ')}"
end

# 3. Put the new cues in groups, after the existing ones.
unless new_ids.empty?
  cg_type = schema.msg(pres.fields_by_name['cue_groups'].type)
  if per_group
    last = doc.nodes.rindex { |n| n.field&.name == 'cue_groups' }
    new_ids.each_with_index do |id, k|
      cg = f_bytes(1, f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase))) + f_bytes(2, f_bytes(1, id))
      doc.nodes.insert(last + 1 + k, node_from(schema, pres.fields_by_name['cue_groups'], cg))
    end
  else
    g = groups.last
    new_ids.each { |id| PE.insert_in_order(g.children, node_from(schema, cg_type.fields_by_name['cue_identifiers'], f_bytes(1, id))) }
    g.dirty = true
  end
end

# Verify, then save through PS.save! (which re-decodes and checks again).
out = PB.encode(doc)
re = PB.decode(schema, out, 'rv.data.Presentation', PB.new_stats)
re_order = PE.kids(re, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
abort 'verify failed: cue count' unless PE.kids(re, 'cues').size == o[:images].size && re_order.size == o[:images].size
abort 'verify failed: presentation UUID changed' unless PE.get(PE.dig(re, 'uuid'), 'string') == doc_uuid
names.each { |n| abort "verify failed: #{n} not referenced" unless out.include?(pct_encode(n).b) }

puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{o[:pro]}: #{cues.size} -> #{o[:images].size} cues (#{per_group ? 'one group per cue' : 'appended to last group'})"
puts plan
puts "images -> #{dest_dir}"
exit if o[:dry]

bdir = File.join(__dir__, '..', 'backups', "#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-replace-images")
FileUtils.mkdir_p(bdir)
FileUtils.cp(pro_path, File.join(bdir, File.basename(pro_path)))
FileUtils.mkdir_p(dest_dir)
o[:images].zip(rels).each { |src, dst| FileUtils.cp(src, dst) unless File.exist?(dst) && FileUtils.compare_file(src, dst) }
before, after = PS.save!(schema, pro_path, 'rv.data.Presentation', orig, doc, false)
puts "saved #{before} -> #{after} bytes; backup in #{File.expand_path(bdir)}"
