# Read-only: inventory a ProPresenter 22 native workspace (SQLite + Loro snapshots).
#
#   ruby inspect_workspace.rb [--ws ROOT] [--kind KIND] [--list]
#
# ProPresenter 22 replaces the legacy protobuf workspace files (Libraries/*.pro,
# Playlists/*, Configuration/*) with DocumentStore/workspace-v1.sqlite3. Each row of its
# workspace_streams table holds a Loro snapshot blob (starts with "loro"), not protobuf.
# This tool only inventories those streams so you know what is there; it never writes,
# and it does not decode Loro contents. Use `pro-crud workspace inspect ROOT` to decode.
#
# --ws defaults to the single workspace under ~/Library/Application Support/RenewedVision/
# ProPresenter/Workspaces that contains DocumentStore/workspace-v1.sqlite3.
require 'open3'
require 'time'

ROOT = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/Workspaces')
o = { ws: nil, kind: nil, list: false }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--kind' then o[:kind] = ARGV.shift
  when '--list' then o[:list] = true
  else abort "unknown option #{a}"
  end
end

if o[:ws].nil?
  cands = Dir.glob(File.join(ROOT, '*', 'DocumentStore', 'workspace-v1.sqlite3')).sort
  abort "no ProPresenter 22 workspace found under #{ROOT}; pass --ws ROOT" if cands.empty?
  abort "several PP 22 workspaces; pass --ws ROOT:\n  #{cands.map { |c| File.dirname(File.dirname(c)) }.join("\n  ")}" if cands.size > 1
  o[:ws] = File.dirname(File.dirname(cands.first))
end
db = File.join(o[:ws], 'DocumentStore', 'workspace-v1.sqlite3')
abort "not a PP 22 workspace (no DocumentStore/workspace-v1.sqlite3): #{o[:ws]}" unless File.file?(db)
abort 'sqlite3 command not found' unless system('which sqlite3 >/dev/null 2>&1')

def sql(db, q)
  out, err, st = Open3.capture3('sqlite3', '-readonly', '-separator', "\t", db, q)
  abort "sqlite3 failed: #{err.strip}" unless st.success?
  out.lines.map { |l| l.chomp.split("\t", -1) }
end

def hb(n)
  n = n.to_i
  return "#{n} B" if n < 1024
  return "#{format('%.1f', n / 1024.0)} KB" if n < 1_048_576
  "#{format('%.1f', n / 1_048_576.0)} MB"
end

puts "workspace: #{o[:ws]}"
puts "database:  #{hb(File.size(db))}  (read-only inventory; streams are Loro snapshots, not protobuf)"
sql(db, 'SELECT key, value FROM workspace_metadata ORDER BY key').each { |k, v| puts "metadata:  #{k}=#{v}" }

where = o[:kind] ? "WHERE kind=#{o[:kind].gsub("'", "''").then { |s| "'#{s}'" }}" : ''
summary = sql(db, <<~SQL)
  SELECT kind, count(*),
         sum(CASE WHEN substr(snapshot, 1, 4) = x'6C6F726F' THEN 1 ELSE 0 END),
         sum(byte_count)
  FROM workspace_streams #{where}
  GROUP BY kind ORDER BY count(*) DESC, kind
SQL

puts "\nstreams by kind (Loro = snapshot starts with 'loro'):"
printf "  %-22s %7s %7s %10s\n", 'kind', 'count', 'loro', 'bytes'
summary.each do |kind, count, loro, bytes|
  printf "  %-22s %7s %7s %10s\n", kind, count, loro, hb(bytes)
end

if o[:list] || o[:kind]
  puts "\nstreams:"
  printf "  %-20s %-7s %-5s %4s %9s  %-19s %-8s %s\n", 'kind', 'scope', 'avail', 'no', 'bytes', 'updated', 'magic', 'core_path'
  rows = sql(db, <<~SQL)
    SELECT kind, scope, availability, byte_count, updated_at_ms, hex(substr(snapshot, 1, 4)), coalesce(core_path, '')
    FROM workspace_streams #{where}
    ORDER BY kind, coalesce(core_path, ''), scope
  SQL
  rows.each_with_index do |(kind, scope, avail, bytes, ms, magic, path), i|
    scope_s = scope == '0' ? 'shared' : 'client'
    magic_s = magic == '6C6F726F' ? 'loro' : magic.empty? ? 'none' : magic
    t = Time.at(ms.to_i / 1000).strftime('%Y-%m-%d %H:%M:%S')
    printf "  %-20s %-7s %-5s %4d %9s  %-19s %-8s %s\n", kind, scope_s, avail == '0' ? 'local' : 'remote', i + 1, hb(bytes), t, magic_s, path
  end
  puts "\n(#{rows.size} rows; scope shared=0 client=1; availability 0=local snapshot present)"
end

puts "\nThis tool is read-only and does not decode Loro. For decoded inspection and supported"
puts "ProPresenter 22 edits, use pro-crud: https://github.com/davbeck/pro-crud"
puts '  pro-crud workspace inspect ROOT'
puts '  pro-crud workspace inventory ROOT --projections'
