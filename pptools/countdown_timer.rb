# Turn the countdown slide (the one after "Announcements") into a ProPresenter timer countdown.
#
#   ruby countdown_timer.rb [--dry-run] [--ws WS] [--pro "Pre-Service/Countdown.pro"]
#                           [--seconds 60] [--timer "Pre-Service Countdown"]
#                           [--font AvenirNext-DemiBold] [--size 260]
#
# On that slide: the countdown video is removed, the text box shows --timer counting down,
# centred in --font (the worship lyrics font), and the slide resets and starts the timer at
# --seconds. Its look and lighting macros stay. Its "clear audio" action is removed, so the
# pre-service music keeps playing under the countdown.
#
# Backs up the file. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      pro: 'Pre-Service/Countdown.pro', seconds: 60.0, timer: 'Pre-Service Countdown',
      font: 'AvenirNext-DemiBold', size: 260.0 }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--pro' then o[:pro] = ARGV.shift
  when '--seconds' then o[:seconds] = ARGV.shift.to_f
  when '--timer' then o[:timer] = ARGV.shift
  when '--font' then o[:font] = ARGV.shift
  when '--size' then o[:size] = ARGV.shift.to_f
  else abort "unknown option #{a}"
  end
end
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')
font = PS.resolve_font(o[:font])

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

def uuid_of(msg)
  PE.get(PE.dig(msg, 'uuid'), 'string')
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

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))

# The timer to drive.
tdoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Configuration', 'Timers')), 'rv.data.TimersDocument', PB.new_stats)
timer = PE.kids(tdoc, 'timers').map(&:children).find { |t| PE.get(t, 'name') == o[:timer] } or abort "no timer \"#{o[:timer]}\""
timer_id = uuid_of(timer)

pro_path = File.join(o[:ws], 'Libraries', o[:pro])
orig = File.binread(pro_path)
doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
cues = PE.kids(doc, 'cues').to_h { |c| [uuid_of(c.children), c] }
ann_i = order.index { |id| PE.get(cues[id].children, 'name') == 'Announcements' } or abort 'no Announcements slide'
cn = cues[order[ann_i + 1]] or abort 'nothing after the Announcements slide'
cue = cn.children

acts = PE.kids(cue, 'actions')
if acts.any? { |a| PE.get(a.children, 'type') == 3 && PE.get(PE.dig(a.children, 'timer.timer_identification.parameter_uuid'), 'string') == timer_id }
  abort "#{o[:pro]}: the countdown slide already runs \"#{o[:timer]}\"; nothing to do"
end

# 1. Drop the countdown video and the clear-audio action.
gone = acts.select do |a|
  t = PE.get(a.children, 'type')
  t == 2 || (t == 5 && PE.get(PE.dig(a.children, 'clear'), 'target_layer') == 1)
end
gone.each { |a| cue.nodes.delete(a) }

# 2. The slide's text box becomes the timer: worship font, centred, white.
slide = PE.kids(cue, 'actions').find { |a| PE.get(a.children, 'type') == 11 } or abort 'countdown cue has no slide'
sa = slide.children
base = PE.dig(sa, 'slide.presentation.base_slide')
el_node = PE.kids(base, 'elements').first or abort 'countdown slide has no text box'
sel = el_node.children                                   # Slide.Element
gel = PE.dig(sel, 'element')                             # Graphics.Element
text = PE.dig(gel, 'text') or abort 'text box has no text'
chain = [cn, slide, PE.kid(sa, 'slide'), PE.kid(PE.dig(sa, 'slide'), 'presentation'),
         PE.kid(PE.dig(sa, 'slide.presentation'), 'base_slide'), el_node, PE.kid(sel, 'element'), PE.kid(gel, 'text')]
attrs = PE.dig(text, 'attributes')
fnt = PE.dig(attrs, 'font')
achain = chain + [PE.kid(text, 'attributes')]
PE.set(fnt, 'name', font[:name], achain + [PE.kid(attrs, 'font')])
PE.set(fnt, 'family', font[:family], achain + [PE.kid(attrs, 'font')])
PE.set(fnt, 'size', o[:size], achain + [PE.kid(attrs, 'font')])
PE.set(PE.dig(attrs, 'paragraph_style'), 'alignment', 2, achain + [PE.kid(attrs, 'paragraph_style')])
PE.set(text, 'vertical_alignment', 1, chain)
fs = (o[:size] * 2).round
label = "#{(o[:seconds] / 60).floor}:#{format('%02d', o[:seconds].to_i % 60)}"
rtf = "{\\rtf1\\ansi\\ansicpg1252\\cocoartf2822\n{\\fonttbl\\f0\\fnil\\fcharset0 #{font[:name]};}\n" \
      "{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;\\csgenericrgb\\c100000\\c100000\\c100000;}\n" \
      "\\pard\\pardirnatural\\qc\\partightenfactor0\n\n\\f0\\fs#{fs} \\cf1 #{label}}"
PE.set(text, 'rtf_data', rtf, chain)
# The box itself draws nothing: no fill, no outline, no box shadow.
%w[fill stroke shadow].each { |k| (n = PE.kid(gel, k)) && gel.nodes.delete(n) }
chain[0..-2].each { |h| h.dirty = true }
(l = PE.kid(sa, 'label')) && sa.nodes.delete(l)
sa.nodes.insert(1, node_for(schema, 'rv.data.Action', 'label', f_bytes(2, "#{label} Countdown")))

# DataLink { timer_text(3) { timer_uuid(1), timer_name(2), timer_format(3) { hour REMOVE_SHORT(3), minute SHORT(1), second LONG(2) } } }
(sel.nodes.select { |n| n.field&.name == 'data_links' }).each { |n| sel.nodes.delete(n) }
fmt = f_varint(1, 3) + f_varint(2, 1) + f_varint(3, 2)
link = f_bytes(3, f_bytes(1, f_bytes(1, timer_id)) + f_bytes(2, o[:timer]) + f_bytes(3, fmt))
PE.insert_in_order(sel, node_for(schema, 'rv.data.Slide.Element', 'data_links', link))
el_node.dirty = true

# 3. Reset and start the timer at --seconds when the slide is taken.
tbytes = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_varint(6, 1) + f_varint(9, 3) +
         f_bytes(25, f_varint(2, 3) + f_bytes(4, f_bytes(1, f_bytes(1, timer_id)) + f_bytes(2, o[:timer])) +
                     f_bytes(10, f_bytes(1, f_double(1, o[:seconds]))))
at = cue.nodes.rindex { |n| n.field&.name == 'actions' }
cue.nodes.insert(at + 1, node_for(schema, 'rv.data.Cue', 'actions', tbytes))
PE.set(cue, 'name', "#{label} Countdown", [cn])
cn.dirty = true

unless o[:dry]
  backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-countdown-timer", __dir__)
  FileUtils.mkdir_p(backup)
  FileUtils.cp(pro_path, backup)
  puts "backup: #{backup}"
end
b = PS.save!(schema, pro_path, 'rv.data.Presentation', orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{o[:pro]}: countdown slide now runs \"#{o[:timer]}\" from #{label} in #{font[:name]} " \
     "#{o[:size].to_i}pt, centred; removed #{gone.size} action(s) (video, clear audio); #{b.join(' -> ')} bytes"
