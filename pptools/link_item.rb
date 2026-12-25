# Links a Planning Center item in a service playlist to a library presentation, so the item
# opens it (like dragging the presentation onto the item in ProPresenter).
#
#   ruby link_item.rb [--dry-run] [--ws WS] --service "Playlist Name" --item "Item Name"
#                     --pro "Library/File.pro"
#
# Leaves an item that is already linked alone. Backs up the playlist. Quit ProPresenter first.
require 'securerandom'
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--service' then o[:service] = ARGV.shift
  when '--item' then o[:item] = ARGV.shift
  when '--pro' then o[:pro] = ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'usage: link_item.rb --service NAME --item NAME --pro FILE' unless o[:service] && o[:item] && o[:pro]
abort "no presentation Libraries/#{o[:pro]}" unless File.exist?(File.join(o[:ws], 'Libraries', o[:pro]))
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

def f_bytes(num, bytes)
  b = bytes.b
  PB.varint((num << 3) | 2) + PB.varint(b.bytesize) + b
end

def f_varint(num, v)
  PB.varint(num << 3) + PB.varint(v)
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
pl_path = File.join(o[:ws], 'Playlists', 'Library')
orig = File.binread(pl_path)
doc = PB.decode(schema, orig, 'rv.data.PlaylistDocument', PB.new_stats)
service = item = chain = nil
PE.each_node(doc) do |n, c|
  service ||= n if n.field&.type == 'rv.data.Playlist' && n.children && PE.get(n.children, 'name') == o[:service]
  next if item || !service || !c.include?(service)
  next unless n.field&.type == 'rv.data.PlaylistItem' && n.children && PE.get(n.children, 'name') == o[:item]
  item, chain = n, c
end
item or abort "no \"#{o[:item]}\" item in playlist \"#{o[:service]}\""
pc = PE.kid(item.children, 'planning_center') or abort "\"#{o[:item]}\" is not a Planning Center item"
if (ld = PE.kid(pc.children, 'linked_data'))
  puts "#{o[:service]}: \"#{o[:item]}\" already linked to #{PE.get(PE.dig(ld.children, 'presentation.document_path.local'), 'path')}; left as is"
  exit
end

abs = File.join(o[:ws], 'Libraries', o[:pro])
url = f_bytes(1, 'file://' + abs.split('/').map { |seg| seg.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |ch| format('%%%02X', ch.ord) } }.join('/')) +
      f_varint(3, 1) + f_bytes(4, f_varint(1, 10) + f_bytes(2, "Libraries/#{o[:pro]}")) # ROOT_SHOW
linked = f_bytes(1, f_bytes(1, SecureRandom.uuid.upcase)) + f_bytes(2, File.basename(o[:pro], '.pro')) + f_bytes(4, f_bytes(1, url))
pc.children.nodes << node_for(schema, 'rv.data.PlaylistItem.PlanningCenter', 'linked_data', linked)
(chain + [item, pc]).each { |h| h.dirty = true }
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{o[:service]}: \"#{o[:item]}\" now opens #{o[:pro]}"
exit if o[:dry]

backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-link-item", __dir__)
FileUtils.mkdir_p(backup)
FileUtils.cp(pl_path, backup)
b = PS.save!(schema, pl_path, 'rv.data.PlaylistDocument', orig, doc, false)
puts "Library playlist #{b.join(' -> ')} bytes; backup: #{backup}"
