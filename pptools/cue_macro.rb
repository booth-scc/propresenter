# Add a macro (e.g. "Sermon", which sends MIDI note 6 to Resolume and lighting) to one cue.
#
#   ruby cue_macro.rb [--dry-run] [--ws WS] --pro "Library/File.pro" --cue N --macro "Name" [--collection "Name"]
#                     [--replace-resolume] [--remove "Other Macro" ...]
#
# Cue N is 1-based in the order the slides show (cue group order). Does nothing if the cue
# already fires that macro. --replace-resolume first removes the cue's other Resolume macros
# (ones sending a channel-1 MIDI note), so it fires exactly one column. Quit ProPresenter first.
# --remove NAME (repeatable) first deletes the cue's macro actions with that exact name, e.g. to swap a look.
require 'securerandom'
require_relative 'ppedit'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--pro' then o[:pro] = ARGV.shift
  when '--cue' then o[:cue] = ARGV.shift.to_i
  when '--macro' then o[:macro] = ARGV.shift
  when '--collection' then o[:collection] = ARGV.shift
  when '--replace-resolume' then o[:replace] = true
  when '--remove' then (o[:remove] ||= []) << ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'usage: cue_macro.rb [--dry-run] --pro LIB/FILE.pro --cue N --macro NAME' unless o[:pro] && o[:cue].to_i.positive? && o[:macro]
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

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
pro_path = File.join(o[:ws], 'Libraries', o[:pro])
doc = PB.decode(schema, File.binread(pro_path), 'rv.data.Presentation', PB.new_stats)
order = PE.kids(doc, 'cue_groups').flat_map { |g| PE.kids(g.children, 'cue_identifiers').map { |i| PE.get(i.children, 'string') } }
want = order[o[:cue] - 1] or abort "no cue #{o[:cue]}"
cue_n = PE.kids(doc, 'cues').find { |c| uuid_of(c.children) == want } or abort "cue #{want} missing"

mdoc = PB.decode(schema, File.binread(File.join(o[:ws], 'Configuration', 'Macros')), 'rv.data.MacrosDocument', PB.new_stats)
colls = PE.kids(mdoc, 'macro_collections').map(&:children)
coll_of = lambda do |mid|
  colls.find { |c| PE.kids(c, 'items').any? { |it| PE.get(PE.dig(it.children, 'macro_id'), 'string') == mid } }
end
hits = PE.kids(mdoc, 'macros').map(&:children).select { |x| PE.get(x, 'name') == o[:macro] }
hits.select! { |x| (c = coll_of.call(uuid_of(x))) && PE.get(c, 'name') == o[:collection] } if o[:collection]
unless hits.size == 1
  where = hits.map { |x| (c = coll_of.call(uuid_of(x))) ? PE.get(c, 'name') : '(no collection)' }
  abort "macro \"#{o[:macro]}\" not found or not unique (#{hits.size}#{where.any? ? ": #{where.join(', ')}" : ''}); pass --collection"
end
m = hits.first
id = uuid_of(m)
coll = coll_of.call(id)

removed = []
if o[:replace]
  resolume_ids = PE.kids(mdoc, 'macros').map(&:children).select do |x|
    PE.kids(x, 'actions').any? { |a| (c = PE.dig(a.children, 'communication.midi_command')) && PE.get(c, 'channel').to_i == 1 }
  end.map { |x| uuid_of(x) } - [id]
  PE.kids(cue_n.children, 'actions').each do |a|
    next unless PE.get(a.children, 'type') == 23
    next unless resolume_ids.include?(PE.get(PE.dig(a.children, 'macro.identification.parameter_uuid'), 'string'))
    removed << PE.get(PE.dig(a.children, 'macro.identification'), 'parameter_name')
    cue_n.children.nodes.delete(a)
  end
  cue_n.dirty = true unless removed.empty?
end

(o[:remove] || []).each do |rm|
  PE.kids(cue_n.children, 'actions').each do |a|
    next unless PE.get(a.children, 'type') == 23
    next unless PE.get(PE.dig(a.children, 'macro.identification'), 'parameter_name') == rm
    removed << rm
    cue_n.children.nodes.delete(a)
  end
  abort "cue #{o[:cue]} has no macro #{rm.inspect} to remove" unless removed.include?(rm)
  cue_n.dirty = true
end

already = PE.kids(cue_n.children, 'actions').any? do |a|
  PE.get(a.children, 'type') == 23 && PE.get(PE.dig(a.children, 'macro.identification.parameter_uuid'), 'string') == id
end
abort "cue #{o[:cue]} already fires \"#{o[:macro]}\"" if already && removed.empty?

# Action: uuid(1), isEnabled(6), type(9)=MACRO, macro(40){ identification(1){ uuid, name, collection } }
ident = f_bytes(1, f_bytes(1, id)) + f_bytes(2, o[:macro])
ident += f_bytes(3, f_bytes(1, f_bytes(1, uuid_of(coll))) + f_bytes(2, PE.get(coll, 'name'))) if coll
unless already
  bytes = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_varint(6, 1) + f_varint(9, 23) + f_bytes(40, f_bytes(1, ident))
  field = schema.msg('rv.data.Cue').fields_by_name['actions']
  tag = PB.varint((field.num << 3) | 2)
  payload = PB.varint(bytes.bytesize) + bytes
  n = PB::Node.new(field.num, 2, tag, payload, tag + payload)
  n.field = field
  n.children = PB.decode(schema, bytes, 'rv.data.Action', PB.new_stats)
  n.dirty = true
  last = cue_n.children.nodes.rindex { |x| x.field&.name == 'actions' }
  cue_n.children.nodes.insert(last ? last + 1 : cue_n.children.nodes.size, n)
  cue_n.dirty = true
end
puts "cue #{o[:cue]}: removed #{removed.map(&:inspect).join(', ')}" unless removed.empty?

out = PB.encode(doc)
st = PB.new_stats
re = PB.decode(schema, out, 'rv.data.Presentation', st)
abort 'verify failed: rebuild mismatch' unless PB.encode(re, force: true) == out
abort "verify failed: #{st[:unknown]} unknown fields" unless st[:unknown].zero?

midi = PE.kids(m, 'actions').map { |a| PE.dig(a.children, 'communication.midi_command') }.compact.map { |c| "note #{PE.get(c, 'note')}" }
puts "#{o[:dry] ? 'DRY RUN: ' : ''}cue #{o[:cue]} (#{PE.get(cue_n.children, 'name')}) += macro \"#{o[:macro]}\"" \
     "#{coll ? " [#{PE.get(coll, 'name')}]" : ''}#{midi.any? ? " (MIDI #{midi.join(', ')})" : ''}"
exit if o[:dry]
File.binwrite("#{pro_path}.pptools-tmp", out)
File.rename("#{pro_path}.pptools-tmp", pro_path)
puts 'done'
