# Adjust a look macro (one that sets an audience look): point its Stage Display at a stage
# layout, and/or make it clear background audio first.
#
#   ruby look_macro.rb [--dry-run] [--ws WS] --macro "Worship" [--stage N] [--clear-audio]
#
# --stage N is the 1-based layout in ProPresenter's stage layout list (Configuration/Stage).
# --clear-audio adds a "Clear Audio" action unless the macro already has one. Repeat --macro to
# apply the same change to several macros. Backs up Macros. Quit ProPresenter first.
require 'fileutils'
require 'securerandom'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      macros: [], screen: 'Stage Display' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--macro' then o[:macros] << ARGV.shift
  when '--stage' then o[:stage] = ARGV.shift.to_i
  when '--clear-audio' then o[:clear] = true
  else abort "unknown option #{a}"
  end
end
abort 'usage: look_macro.rb --macro NAME [--stage N] [--clear-audio]' if o[:macros].empty? || !(o[:stage] || o[:clear])
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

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
if o[:stage]
  sdoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Configuration', 'Stage')), 'rv.data.Stage.Document', PB.new_stats)
  layout = PE.kids(sdoc, 'layouts')[o[:stage] - 1] or abort "no stage layout #{o[:stage]}"
  layout_id = uuid_of(layout.children)
  layout_name = PE.get(layout.children, 'name')
end

path = File.join(o[:ws], 'Configuration', 'Macros')
orig = File.binread(path)
md = PB.decode(schema, orig, 'rv.data.MacrosDocument', PB.new_stats)
looks = PE.kids(md, 'macros').select { |m| PE.kids(m.children, 'actions').any? { |a| PE.get(a.children, 'type') == 18 } }

o[:macros].each do |name|
  hits = looks.select { |m| PE.get(m.children, 'name') == name }
  abort "look macro #{name.inspect} not found or not unique (#{hits.size})" unless hits.size == 1
  mn = hits.first
  m = mn.children
  if o[:stage]
    stage = PE.kids(m, 'actions').find { |a| PE.get(a.children, 'type') == 1 } or abort "#{name}: no Stage action"
    asg = PE.kids(PE.dig(stage.children, 'stage'), 'stage_screen_assignments').find do |s|
      PE.get(PE.dig(s.children, 'screen'), 'parameter_name') == o[:screen]
    end or abort "#{name}: no #{o[:screen]} assignment"
    lay = PE.dig(asg.children, 'layout')
    was = PE.get(lay, 'parameter_name')
    PE.set(PE.dig(lay, 'parameter_uuid'), 'string', layout_id, [])
    PE.set(lay, 'parameter_name', layout_name, [])
    puts "#{name}: #{o[:screen]} #{was.inspect} -> layout #{o[:stage]} #{layout_name.inspect}"
  end
  if o[:clear]
    if PE.kids(m, 'actions').any? { |a| PE.get(a.children, 'type') == 5 && PE.get(PE.dig(a.children, 'clear'), 'target_layer') == 1 }
      puts "#{name}: already clears audio"
    else
      # Action{ name, type CLEAR(5), clear{ target_layer AUDIO(1) } }, placed first.
      bytes = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_bytes(2, 'Clear Audio') + f_varint(6, 1) +
              f_varint(9, 5) + f_bytes(26, f_varint(2, 1))
      first = m.nodes.index { |n| n.field&.name == 'actions' }
      m.nodes.insert(first, node_for(schema, 'rv.data.MacrosDocument.Macro', 'actions', bytes))
      puts "#{name}: now clears background audio first"
    end
  end
  mn.dirty = true
end

out = PB.encode(md, force: true)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.MacrosDocument', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Macros #{orig.bytesize} -> #{out.bytesize} bytes"
exit if o[:dry]
dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-look-macro", __dir__)
FileUtils.mkdir_p(dir)
FileUtils.cp(path, dir)
File.binwrite("#{path}.pptools-tmp", out)
File.rename("#{path}.pptools-tmp", path)
puts "backup: #{dir}"
