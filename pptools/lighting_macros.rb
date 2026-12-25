# Build a "Lighting Looks" macro collection: one macro per Lightkey Control Panel cue, each sending
# that cue's channel-2 note (the same map lightkey_midi.rb binds in Lightkey). Channel 2 keeps these
# off the Resolume map, which only listens to channel 1.
#
#   ruby lighting_macros.rb [--dry-run] [--ws WS] [--model MACRO]
#
# New macros copy their MIDI action from --model (default "Countdown"): an existing macro whose
# MIDI action already points at your ProPresenter MIDI device, so the device carries over.
#
# Re-runnable: only looks without a macro are created, and they're appended to the collection.
# Backs up Macros first. Quit ProPresenter before a real run.
require 'fileutils'
require 'securerandom'
require_relative 'ppstyle'

o = { dry: false, model: 'Countdown', ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--model' then o[:model] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

COLLECTION = 'Lighting Looks'.freeze
COLOR = [1.0, 0.8, 0.2, 1.0].freeze
CHANNEL = 2
# EXAMPLE map from the church that wrote this tool: replace it with your own looks.
# [macro name, channel-2 note]; keep in step with lightkey_midi.rb MAP
LOOKS = [
  ['Lights: Pre and Post Service', 0],
  ['Lights: Sermon Look', 1],
  ['Lights: Blue Look', 2],
  ['Lights: Purple Look', 3],
  ['Lights: Magenta Look', 4],
  ['Lights: White/Orange', 5],
  ['Lights: Sea Foam/Orange', 6],
  ['Lights: Deep Red', 7],
  ['Lights: Deep Blue', 8],
  ['Lights: Deep Purple', 9],
  ['Lights: Deep Cyan', 10],
  ['Lights: White', 11],
  ['Lights: House Full', 20],
  ['Lights: House Dim', 21],
  ['Lights: Blackout', 22],
  ['Lights: Bubbles', 23],
  ['Lights: House Dark', 24],
  ['Lights: House Medium', 25],
  ['Lights: House Off', 26]
].freeze

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
path = File.join(o[:ws], 'Configuration', 'Macros')
orig = File.binread(path)
md = PB.decode(schema, orig, 'rv.data.MacrosDocument', PB.new_stats)

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def uuid_msg(num, id = SecureRandom.uuid.upcase)
  f_bytes(num, f_bytes(1, id))
end

def uuid_of(msg)
  PE.get(PE.dig(msg, 'uuid'), 'string')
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

def copy(schema, msg)
  PB.decode(schema, PB.encode(msg), msg.type, PB.new_stats)
end

def set_uuid(msg, chain, id = SecureRandom.uuid.upcase)
  un = PE.kid(msg, 'uuid')
  PE.set(un.children, 'string', id, chain + [un])
  id
end

holder = PB::Node.new(0, 2, '', '', '')
coll_node = PE.kids(md, 'macro_collections').find { |c| PE.get(c.children, 'name') == COLLECTION }
macros = PE.kids(md, 'macros').map(&:children)
have = macros.map { |m| PE.get(m, 'name') }
todo = LOOKS.reject { |name, _| have.include?(name) }
abort 'every look already has a macro; nothing done' if todo.empty?
src = macros.find { |m| PE.get(m, 'name') == o[:model] } or abort "no #{o[:model].inspect} macro to copy (use --model)"
midi_src = PE.kids(src, 'actions').map(&:children).find { |a| PE.kid(a, 'communication') } or abort "#{o[:model]} has no MIDI action"

new_ids = todo.map do |name, note|
  m = copy(schema, src)
  set_uuid(m, [holder])
  PE.set(m, 'name', name, [holder])
  cn, cm = PE.ensure_msg(m, 'color', [holder])
  %w[red green blue alpha].zip(COLOR).each { |k, v| PE.set(cm, k, v, [holder, cn]) }
  m.nodes.reject! { |n| n.field&.name == 'actions' }
  midi = copy(schema, midi_src)
  set_uuid(midi, [holder])
  cmn = PE.kid(midi, 'communication')
  mc = PE.kid(cmn.children, 'midi_command')
  PE.set(mc.children, 'channel', CHANNEL, [holder, cmn, mc])
  PE.set(mc.children, 'note', note, [holder, cmn, mc])
  add(schema, m, 'actions', PB.encode(midi))
  add(schema, md, 'macros', PB.encode(m))
  puts format('  %-30s ch %d note %2d', name, CHANNEL, note)
  uuid_of(m)
end
items = new_ids.map { |id| f_bytes(3, uuid_msg(1, id)) }.join
if coll_node
  new_ids.each { |id| add(schema, coll_node.children, 'items', uuid_msg(1, id)) }
  coll_node.dirty = true
else
  add(schema, md, 'macro_collections', uuid_msg(1) + f_bytes(2, COLLECTION) + items)
end

unless o[:dry]
  dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-lighting-macros", __dir__)
  FileUtils.mkdir_p(dir)
  FileUtils.cp(path, dir)
  puts "backup: #{dir}"
end
b = PS.save!(schema, path, 'rv.data.MacrosDocument', orig, md, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}Macros #{b.join(' -> ')} bytes"
