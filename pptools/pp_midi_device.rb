# Point every MIDI macro action at one ProPresenter MIDI device.
#
#   ruby pp_midi_device.rb [--ws WS]                         list MIDI macro actions and devices
#   ruby pp_midi_device.rb [--dry-run] --uuid UUID --name NAME
#
# Macros store the device by UUID, so a newly added device (Settings > Devices) leaves
# existing MIDI macros pointing at nothing. Only device_identification changes; notes,
# channels and velocities are untouched. Backs up Macros first. Quit ProPresenter before a real run.
require 'fileutils'
require_relative 'ppstyle'

ws = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter')
dry = false
uuid = name = nil
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--ws' then ws = File.expand_path(ARGV.shift)
  when '--dry-run' then dry = true
  when '--uuid' then uuid = ARGV.shift.upcase
  when '--name' then name = ARGV.shift
  else abort "unknown option #{a}"
  end
end
abort 'need both --uuid and --name' if uuid.nil? ^ name.nil?
abort "bad --uuid #{uuid}" if uuid && uuid !~ /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

path = File.join(ws, 'Configuration', 'Macros')
devices = File.join(ws, 'Configuration', 'CommunicationDevices')
PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
orig = File.binread(path)
doc = PB.decode(schema, orig, 'rv.data.MacrosDocument', PB.new_stats)

# [macro name, action node chain, communication message]
midi = []
PE.kids(doc, 'macros').each do |mn|
  PE.kids(mn.children, 'actions').each do |an|
    cn = PE.kid(an.children, 'communication') or next
    next unless PE.kid(cn.children, 'midi_command')
    midi << [PE.get(mn.children, 'name'), [mn, an, cn], cn.children]
  end
end

unless uuid
  puts "MIDI macro actions (#{midi.size}):"
  midi.each do |mname, _, comm|
    id = PE.dig(comm, 'device_identification')
    m = PE.dig(comm, 'midi_command')
    puts format('  %-32s note %3d  ch %2d  vel %3d  -> %s (%s)', mname, PE.get(m, 'note'), PE.get(m, 'channel'),
                PE.get(m, 'intensity'), PE.get(id, 'parameter_name'), PE.get(PE.dig(id, 'parameter_uuid'), 'string'))
  end
  puts "\nConfiguration/CommunicationDevices:"
  puts File.file?(devices) ? File.read(devices)[0, 4000] : '  (missing)'
  exit
end

abort 'ProPresenter is running; quit it first' if !dry && system('pgrep -xq ProPresenter')
abort 'no MIDI macro actions found' if midi.empty?

changed = 0
midi.each do |mname, chain, comm|
  idn, id = PE.ensure_msg(comm, 'device_identification', chain)
  un, u = PE.ensure_msg(id, 'parameter_uuid', chain + [idn])
  next if PE.get(u, 'string') == uuid && PE.get(id, 'parameter_name') == name
  PE.set(u, 'string', uuid, chain + [idn, un])
  PE.set(id, 'parameter_name', name, chain + [idn])
  changed += 1
  puts "  #{mname}"
end
abort "all #{midi.size} MIDI actions already point at #{name}" if changed.zero?

unless dry
  dir = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-midi-device", __dir__)
  FileUtils.mkdir_p(dir)
  FileUtils.cp(path, dir)
  puts "backup: #{dir}"
end
before, after = PS.save!(schema, path, 'rv.data.MacrosDocument', orig, doc, dry)
puts "#{dry ? 'DRY RUN: ' : ''}#{changed} MIDI actions -> #{name} (#{uuid}); Macros #{before} -> #{after} bytes"
