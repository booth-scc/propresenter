# Read-only: report which ProPresenter workspace is active on this Mac and its format.
#
#   ruby workspace_probe.rb [--json] [--registry PATH]
#
# ProPresenter 22 keeps its active workspace in the Workspaces registry and stores documents
# as Loro snapshots in SQLite. A retained ProPresenter 7 folder (for example
# ~/Documents/ProPresenter on a migrated Mac) may still exist and even pass check.rb, but
# ProPresenter 22 never reads it. This probe tells the handoff which workspace ProPresenter
# actually uses so nobody infers "native handoff OK" from the wrong folder.
#
# Exit status is 0 whenever a probe ran, even if no workspace was found (format "none").
require 'json'
require 'open3'

REGISTRY = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/Workspaces/registry-v1.sqlite3')
LEGACY_DEFAULT = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter')
LEGACY_DOCUMENTS = File.expand_path('~/Documents/ProPresenter')

o = { json: false, registry: REGISTRY }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--json' then o[:json] = true
  when '--registry' then o[:registry] = File.expand_path(ARGV.shift)
  else abort "unknown option #{a}"
  end
end

def sql(db, q)
  out, err, st = Open3.capture3('sqlite3', '-readonly', '-separator', "\t", db, q)
  return [nil, err.strip] unless st.success?
  rows = out.lines.map { |l| l.chomp.split("\t", -1) }
  [rows, nil]
rescue Errno::ENOENT
  [nil, 'sqlite3 command not found']
end

def native_format?(root)
  File.file?(File.join(root, 'DocumentStore', 'workspace-v1.sqlite3'))
end

def snapshot_magic(root)
  db = File.join(root, 'DocumentStore', 'workspace-v1.sqlite3')
  rows, = sql(db, 'SELECT hex(substr(snapshot,1,4)) FROM workspace_streams LIMIT 1;')
  return 'unknown' if rows.nil? || rows.empty? || rows[0][0].nil? || rows[0][0].empty?
  rows[0][0].downcase == '6c6f726f' ? 'loro' : 'not-loro'
end

def pp7_workspace?(root)
  return false unless File.directory?(root)
  return true if File.directory?(File.join(root, 'Libraries')) ||
                 File.directory?(File.join(root, 'Playlists')) ||
                 File.directory?(File.join(root, 'Configuration'))
  !Dir.glob(File.join(root, '**', '*.pro')).empty?
end

def pro_count(root)
  Dir.glob(File.join(root, '**', '*.pro')).size
end

def legacy_hints(exclude)
  roots = [LEGACY_DEFAULT, LEGACY_DOCUMENTS].uniq.reject { |r| exclude.include?(r) }
  roots.select { |r| pp7_workspace?(r) }.map do |r|
    {
      'root' => r,
      'protobuf_files' => pro_count(r),
      'note' => 'Retained ProPresenter 7 workspace. ProPresenter 22 does not read it; ' \
                'check.rb passing here does not mean the active workspace is PP 7.'
    }
  end
end

result = {
  'format' => 'none',
  'active' => nil,
  'registry' => File.file?(o[:registry]) ? o[:registry] : nil,
  'pp7_write_tools_safe' => false,
  'handoff' => nil,
  'legacy_pp7' => [],
  'other_pp22' => []
}

# Any ProPresenter 22 install leaves a Workspaces registry or native workspace folders.
# Never call a retained PP 7 folder "active" when PP 22 traces exist on the machine.
trace_dirs = [File.dirname(o[:registry]), File.dirname(REGISTRY)].uniq
pp22_traces = [o[:registry], REGISTRY].uniq.any? { |p| File.file?(p) } ||
              trace_dirs.any? do |dir|
                !Dir.glob(File.join(dir, '*', 'DocumentStore', 'workspace-v1.sqlite3')).empty?
              end

registry_rows = nil
if File.file?(o[:registry])
  registry_rows, err = sql(o[:registry], 'SELECT local_uuid, root_path, display_name, schema_version, availability FROM workspaces;')
  registry_rows = nil if err
  meta, = sql(o[:registry], 'SELECT value FROM meta WHERE key = \'active_local_uuid\';')
  active_uuid = meta && meta[0] && meta[0][0]
  active_row = registry_rows && registry_rows.find { |r| r[0] == active_uuid }
  if active_row
    uuid, root, name, schema, availability = active_row
    root = File.expand_path(root)
    if native_format?(root)
      result['format'] = 'pp22-native-loro-sqlite'
      result['active'] = {
        'root' => root,
        'local_uuid' => uuid,
        'display_name' => name,
        'schema_version' => schema,
        'availability' => availability,
        'snapshot_magic' => snapshot_magic(root),
        'source' => 'registry active_local_uuid'
      }
      result['pp7_write_tools_safe'] = false
      result['handoff'] = {
        'native_format' => 'probundle',
        'tool' => 'pro-crud',
        'note' => 'Build a full-bleed image .probundle (pro-crud, target-version 22) and import it ' \
                  'through ProPresenter 22. Do not point pptools write tools at this workspace.'
      }
      result['legacy_pp7'] = legacy_hints([root])
      result['other_pp22'] = registry_rows.reject { |r| r[0] == uuid }.map do |r|
        { 'root' => r[1], 'local_uuid' => r[0], 'schema_version' => r[3], 'local_present' => File.directory?(r[1]) }
      end
    else
      result['format'] = 'pp22-native-missing'
      result['active'] = { 'root' => root, 'local_uuid' => uuid, 'source' => 'registry active_local_uuid' }
      result['legacy_pp7'] = legacy_hints([root])
    end
  else
    result['legacy_pp7'] = legacy_hints([])
  end
else
  result['legacy_pp7'] = legacy_hints([])
end

if result['format'] == 'none' && !pp22_traces && !result['legacy_pp7'].empty?
  legacy = result['legacy_pp7'].first
  result['format'] = 'pp7-protobuf'
  result['active'] = {
    'root' => legacy['root'],
    'protobuf_files' => legacy['protobuf_files'],
    'source' => legacy['root'] == LEGACY_DEFAULT ? 'default PP7 workspace path' : 'PP7 workspace folder'
  }
  result['pp7_write_tools_safe'] = true
  result['handoff'] = {
    'native_format' => 'pro',
    'tool' => 'pptools',
    'note' => 'Run check.rb against this active workspace first. sermon_slides.rb / replace_images.rb ' \
              'may write it after the check passes; quit ProPresenter and back up first.'
  }
  result['legacy_pp7'] = result['legacy_pp7'].drop(1)
elsif result['format'] == 'none' && pp22_traces
  result['format'] = 'pp22-unregistered'
  result['handoff'] = {
    'native_format' => 'probundle',
    'tool' => 'pro-crud',
    'note' => 'ProPresenter 22 traces exist but no active workspace row was found in the registry. ' \
              'Inspect registry-v1.sqlite3 (meta.active_local_uuid) or pass --registry PATH; do not fall ' \
              'back to a retained PP 7 folder.'
  }
end

if o[:json]
  puts JSON.pretty_generate(result)
  exit 0
end

puts 'ProPresenter workspace probe'
puts "format: #{result['format']}"
if result['active']
  a = result['active']
  puts "active: #{a['root']}"
  puts "  source:   #{a['source']}" if a['source']
  puts "  schema:   #{a['schema_version']}" if a['schema_version']
  puts "  snapshots: #{a['snapshot_magic']}" if a['snapshot_magic']
  puts "  .pro files: #{a['protobuf_files']}" if a['protobuf_files']
end
if result['registry']
  puts "registry: #{result['registry']}"
end
puts "pptools write tools safe on active workspace: #{result['pp7_write_tools_safe'] ? 'yes (PP 7 protobuf only; run check.rb first)' : 'NO'}"
if result['format'] == 'pp22-native-loro-sqlite'
  puts 'handoff:  foh-slides PP 22 branch -> pro-crud .probundle (target-version 22) -> import in ProPresenter 22'
  puts '          Do not run pptools write tools (sermon_slides.rb, replace_images.rb, ...) against this workspace.'
elsif result['format'] == 'pp22-unregistered'
  puts 'handoff:  ProPresenter 22 workspace traces exist, but no active workspace row was found.'
  puts '          Inspect registry-v1.sqlite3 (meta.active_local_uuid) or pass --registry PATH;'
  puts '          do not fall back to a retained ProPresenter 7 folder.'
elsif result['format'] == 'pp7-protobuf'
  puts 'handoff:  PP 7 protobuf (.pro) is safe after `ruby check.rb` passes on the active workspace above.'
end
unless result['legacy_pp7'].empty?
  puts 'legacy PP 7 workspace(s) present but not active:'
  result['legacy_pp7'].each do |l|
    puts "  #{l['root']} (#{l['protobuf_files']} .pro files) — ignored by ProPresenter 22; check.rb passing here is NOT a handoff green light"
  end
end
unless result['other_pp22'].empty?
  puts 'other registered PP 22 workspaces (not active):'
  result['other_pp22'].each { |w| puts "  #{w['root']}" }
end
