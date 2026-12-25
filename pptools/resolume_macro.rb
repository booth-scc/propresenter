# Add a Resolume service-cue macro (MIDI Note On, channel 1) to the "Service Cues (Resolume)"
# collection, copied from the Walk-Out macro so it uses the same device and color.
#
#   ruby resolume_macro.rb [--dry-run] [--ws WS] --name Communion --note 7
#
# The note must also be in resolume_midi.rb's map (EXTRA) so Arena triggers a column for it.
# Does nothing if a macro with that name exists. Backs up Macros. Quit ProPresenter first.
require 'fileutils'
require 'securerandom'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter'),
      collection: 'Service Cues (Resolume)', from: 'Walk-Out' }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--name' then o[:name] = ARGV.shift
  when '--note' then o[:note] = ARGV.shift.to_i
  else abort "unknown option #{a}"
  end
end
abort 'usage: resolume_macro.rb --name NAME --note N' unless o[:name] && o[:note]
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def add(schema, holder, name, bytes)
  field = schema.msg(holder.type).fields_by_name[name]
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, field.type, PB.new_stats)
  n.dirty = true
  PE.insert_in_order(holder, n)
  n
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
path = File.join(o[:ws], 'Configuration', 'Macros')
orig = File.binread(path)
md = PB.decode(schema, orig, 'rv.data.MacrosDocument', PB.new_stats)
macros = PE.kids(md, 'macros').map(&:children)
abort "a macro named #{o[:name].inspect} already exists; nothing done" if macros.any? { |m| PE.get(m, 'name') == o[:name] }
# The Resolume Walk-Out macro is the one with a MIDI action.
src = macros.find { |m| PE.get(m, 'name') == o[:from] && PE.kids(m, 'actions').any? { |a| PE.kid(a.children, 'communication') } } or
  abort "no MIDI macro #{o[:from].inspect} to copy"
used = macros.select { |m| PE.kids(m, 'actions').any? { |a| (c = PE.dig(a.children, 'communication.midi_command')) && PE.get(c, 'channel') == 1 && PE.get(c, 'note') == o[:note] } }
abort "note #{o[:note]} is already sent by #{used.map { |m| PE.get(m, 'name') }.join(', ')}" unless used.empty?

m = PB.decode(schema, PB.encode(src, force: true), src.type, PB.new_stats)
id = SecureRandom.uuid.upcase
PE.set(PE.dig(m, 'uuid'), 'string', id, [])
PE.set(m, 'name', o[:name], [])
PE.kids(m, 'actions').each do |a|
  PE.set(PE.dig(a.children, 'uuid'), 'string', SecureRandom.uuid.upcase, [])
  (c = PE.dig(a.children, 'communication.midi_command')) && PE.set(c, 'note', o[:note], [])
end
add(schema, md, 'macros', PB.encode(m, force: true))
coll = PE.kids(md, 'macro_collections').find { |c| PE.get(c.children, 'name') == o[:collection] } or abort "no collection #{o[:collection].inspect}"
add(schema, coll.children, 'items', f_bytes(1, f_bytes(1, id)))
coll.dirty = true
puts "#{o[:dry] ? 'DRY RUN: ' : ''}macro #{o[:name].inspect} (ch 1 note #{o[:note]}) added to #{o[:collection].inspect}"

unless o[:dry]
  dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-resolume-macro", __dir__)
  FileUtils.mkdir_p(dir)
  FileUtils.cp(path, dir)
  puts "backup: #{dir}"
end
b = PS.save!(schema, path, 'rv.data.MacrosDocument', orig, md, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Macros #{b.join(' -> ')} bytes"
