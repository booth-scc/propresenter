# Read-only media report: bins and their items, missing files, unused files, duplicates.
#
#   ruby media.rb [--ws WORKSPACE] [--list]
#
# --list prints every item per bin; default prints a summary plus problems.
require 'digest'
require_relative 'ppedit'

ws = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter')
list = false
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--ws' then ws = File.expand_path(ARGV.shift)
  when '--list' then list = true
  end
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
HOME = File.expand_path('~')
ROOTS = {
  1 => '/', 2 => HOME, 3 => "#{HOME}/Documents", 4 => "#{HOME}/Downloads", 5 => "#{HOME}/Music",
  6 => "#{HOME}/Pictures", 7 => "#{HOME}/Movies", 8 => "#{HOME}/Library/Application Support",
  9 => '/Users/Shared', 10 => ws, 11 => "#{HOME}/Desktop"
}.freeze

# Resolve a URL message to a local file path (or nil).
# ROOT_CURRENT_RESOURCE (12) is relative to the folder of the document holding the URL.
def resolve(url, doc_dir = nil)
  local = PE.dig(url, 'local')
  if local
    r = PE.get(local, 'root')
    root = r == 12 ? doc_dir : ROOTS[r]
    path = PE.get(local, 'path')
    return File.join(root, path) if root && !path.empty?
  end
  abs = PE.get(url, 'absolute_string')
  return nil unless abs&.start_with?('file://')
  abs.sub('file://', '').b.gsub(/%([0-9A-Fa-f]{2})/n) { Regexp.last_match(1).hex.chr }.force_encoding('UTF-8')
end

TYPES = {
  /\.pro\z/ => 'rv.data.Presentation',
  %r{/Playlists/[^/]+\z} => 'rv.data.PlaylistDocument',
  %r{/Themes/.+/Theme\z} => 'rv.data.Template.Document',
  %r{/Configuration/Props\z} => 'rv.data.PropDocument',
  %r{/Configuration/Stage\z} => 'rv.data.Stage.Document',
  %r{/Configuration/Workspace\z} => 'rv.data.ProPresenterWorkspace',
  %r{/Configuration/Macros\z} => 'rv.data.MacrosDocument',
  %r{/Configuration/Messages\z} => 'rv.data.MessageDocument'
}.freeze

# 1. Every file reference in every ProPresenter document, with who uses it.
refs = Hash.new { |h, k| h[k] = [] }
foreign = Hash.new(0)
Dir.glob(File.join(ws, '**', '*')).sort.each do |path|
  next unless File.file?(path)
  next if path.start_with?(File.join(ws, 'Media/'))
  type = TYPES.find { |re, _| path =~ re }&.last
  next unless type
  doc = PB.decode(schema, File.binread(path), type, PB.new_stats)
  owner = path.sub("#{ws}/", '')
  PE.each_node(doc) do |n, _|
    next unless n.children && n.field&.type == 'rv.data.URL'
    abs = PE.get(n.children, 'absolute_string')
    if abs =~ %r{\Afile:///Users/([^/]+)/} && Regexp.last_match(1) != File.basename(HOME)
      foreign[Regexp.last_match(1)] += 1
    end
    f = resolve(n.children, File.dirname(path))
    next unless f
    next if f.end_with?('.pro') || f =~ %r{/Libraries/}
    refs[File.expand_path(f).unicode_normalize(:nfc)] << owner
  end
end

# 2. Media bin structure.
bins = []
mdoc = PB.decode(schema, File.binread(File.join(ws, 'Playlists', 'Media')), 'rv.data.PlaylistDocument', PB.new_stats)
# One pass: each Playlist node is a bin; its depth is how many Playlists enclose it.
# Items belong to the nearest enclosing Playlist.
bin_of = {}
PE.each_node(mdoc) do |n, chain|
  next unless n.children
  if n.field&.type == 'rv.data.Playlist'
    depth = chain.count { |c| c.field&.type == 'rv.data.Playlist' }
    bin_of[n] = [depth, PE.get(n.children, 'name'), []]
    bins << bin_of[n]
  elsif n.field&.type == 'rv.data.PlaylistItem' && n.field.name != 'linked_data'
    owner = chain.reverse.find { |c| c.field&.type == 'rv.data.Playlist' }
    next unless owner
    file = nil
    PE.each_node(n.children) do |u, _|
      next unless u.children && u.field&.type == 'rv.data.URL' && file.nil?
      file = resolve(u.children)
    end
    bin_of[owner][2] << [PE.get(n.children, 'name'), file]
  end
end

def human(bytes)
  units = %w[B KB MB GB]
  i = 0
  f = bytes.to_f
  while f >= 1024 && i < units.size - 1
    f /= 1024
    i += 1
  end
  format(i.zero? ? '%d %s' : '%.1f %s', f, units[i])
end

puts 'MEDIA BIN'
bins.each do |depth, name, items|
  next if items.empty? && depth.zero?
  missing = items.count { |_, f| f.nil? || !File.exist?(f) }
  size = items.sum { |_, f| f && File.exist?(f) ? File.size(f) : 0 }
  puts "#{'  ' * depth}#{name}: #{items.size} items, #{human(size)}#{missing.positive? ? ", #{missing} MISSING" : ''}"
  items.each do |iname, f|
    ok = f && File.exist?(f)
    next unless list || !ok
    shown = f ? f.sub("#{ws}/", '') : '(no file)'
    puts "#{'  ' * depth}  #{ok ? '   ' : 'XX '}#{iname}  ->  #{shown}"
  end
end

# 3. Everything referenced but missing (outside the bin too).
missing = refs.keys.reject { |f| File.exist?(f) }.sort
puts "\nMISSING FILES referenced anywhere: #{missing.size}"
missing.each { |f| puts "  #{f.sub("#{ws}/", '')}  (used by #{refs[f].uniq.first(3).join(', ')})" }

# 4. Files in the Media folder nothing references.
media_files = Dir.glob(File.join(ws, 'Media', '**', '*')).select { |f| File.file?(f) && File.basename(f) != '.DS_Store' }
used = refs.keys.map { |f| f.unicode_normalize(:nfc) }.to_h { |f| [f, true] }
unused = media_files.reject { |f| used[File.expand_path(f).unicode_normalize(:nfc)] }.sort
puts "\nUNUSED in Media folder: #{unused.size} of #{media_files.size} files, #{human(unused.sum { |f| File.size(f) })}"
unused.group_by { |f| File.dirname(f).sub("#{ws}/", '') }.each do |dir, fs|
  puts "  #{dir}/ (#{fs.size}, #{human(fs.sum { |f| File.size(f) })})"
  fs.first(list ? fs.size : 8).each { |f| puts "    #{File.basename(f)}  #{human(File.size(f))}" }
  puts "    ... #{fs.size - 8} more (use --list)" if !list && fs.size > 8
end

# 5. Exact duplicate files (same size, then same content hash).
dups = media_files.group_by { |f| File.size(f) }.values.select { |g| g.size > 1 }
          .flat_map { |g| g.group_by { |f| Digest::SHA256.file(f).hexdigest }.values.select { |h| h.size > 1 } }
puts "\nDUPLICATE FILES: #{dups.size} sets, #{human(dups.sum { |g| File.size(g.first) * (g.size - 1) })} reclaimable"
dups.each { |g| puts "  #{g.map { |f| f.sub("#{ws}/", '') }.join('  ==  ')}" }

puts "\nREFERENCES with another computer's user folder in the full address (still resolve by relative path):"
foreign.each { |u, c| puts "  /Users/#{u}/...  #{c} refs" }
puts "  none" if foreign.empty?
