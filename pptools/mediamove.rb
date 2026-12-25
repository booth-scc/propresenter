# Move media files into a subfolder of Media/Assets and rewrite every reference to them.
#
#   ruby mediamove.rb [--dry-run] [--ws WS] --to "Subfolder" --list FILE_WITH_NAMES
#   ruby mediamove.rb [--dry-run] [--ws WS] --to "Subfolder" "name.png" ...
#
# Names are file names inside Media/Assets. References are rewritten in presentations,
# playlists (including the media bin), themes, props, stage, macros, messages and the workspace.
# Quit ProPresenter before a real run.
require 'fileutils'
require_relative 'ppedit'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
names = []
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--to' then o[:to] = ARGV.shift
  when '--list' then names.concat(File.readlines(ARGV.shift, chomp: true).reject(&:empty?))
  else names << a
  end
end
abort 'usage: mediamove.rb [--dry-run] [--ws WS] --to SUBFOLDER (--list FILE | NAME ...)' if o[:to].nil? || names.empty?
abort 'subfolder must be a single folder name' if o[:to].include?('/')

def nfc(s)
  s.dup.force_encoding('UTF-8').unicode_normalize(:nfc)
end

def pct_encode(s)
  s.b.gsub(/[^A-Za-z0-9._~()'!*\-]/n) { |c| format('%%%02X', c.ord) }
end

def pct_decode(s)
  s.b.gsub(/%([0-9A-Fa-f]{2})/n) { Regexp.last_match(1).hex.chr }.force_encoding('UTF-8')
end

assets = File.join(o[:ws], 'Media', 'Assets')
dest = File.join(assets, o[:to])
on_disk = Dir.children(assets).map { |f| [nfc(f), f] }.to_h
moving = {}
names.each do |n|
  real = on_disk[nfc(n)] or abort "not in Media/Assets: #{n}"
  abort "already exists in #{o[:to]}: #{n}" if File.exist?(File.join(dest, real))
  moving[nfc(real)] = real
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
TYPES = {
  /\.pro\z/ => 'rv.data.Presentation',
  %r{/Playlists/[^/]+\z} => 'rv.data.PlaylistDocument',
  %r{/Themes/.+/Theme\z} => 'rv.data.Template.Document',
  %r{/Configuration/Props\z} => 'rv.data.PropDocument',
  %r{/Configuration/Stage\z} => 'rv.data.Stage.Document',
  %r{/Configuration/Macros\z} => 'rv.data.MacrosDocument',
  %r{/Configuration/Messages\z} => 'rv.data.MessageDocument',
  %r{/Configuration/Workspace\z} => 'rv.data.ProPresenterWorkspace'
}.freeze

LOCAL_RE = %r{\AMedia/Assets/([^/]+)\z}
ABS_RE = %r{/Media/Assets/([^/]+)\z}

pending = []
counts = Hash.new(0)
Dir.glob(File.join(o[:ws], '**', '*')).sort.each do |path|
  next unless File.file?(path)
  next if path.start_with?(File.join(o[:ws], 'Media/'))
  type = TYPES.find { |re, _| path =~ re }&.last
  next unless type
  orig = File.binread(path)
  doc = PB.decode(schema, orig, type, PB.new_stats)
  touched = 0
  PE.each_node(doc) do |n, chain|
    next unless n.children && n.field&.type == 'rv.data.URL'
    url = n.children
    hold = chain + [n]
    local_n = PE.kid(url, 'local')
    if local_n && PE.get(local_n.children, 'root') == 10
      p = PE.get(local_n.children, 'path')
      if (m = LOCAL_RE.match(p)) && moving[nfc(m[1])]
        PE.set(local_n.children, 'path', "Media/Assets/#{o[:to]}/#{m[1]}", hold + [local_n])
        counts[moving[nfc(m[1])]] += 1
        touched += 1
      end
    end
    abs = PE.get(url, 'absolute_string')
    if (m = ABS_RE.match(abs)) && moving[nfc(pct_decode(m[1]))]
      PE.set(url, 'absolute_string', abs.sub(ABS_RE, "/Media/Assets/#{pct_encode(o[:to])}/#{m[1]}"), hold)
      touched += 1
    end
  end
  next if touched.zero?
  out = PB.encode(doc)
  st = PB.new_stats
  re = PB.decode(schema, out, type, st)
  abort "verify failed (#{path}): rebuild mismatch" unless PB.encode(re, force: true) == out
  abort "verify failed (#{path}): unknown fields" unless st[:unknown].zero?
  moving.each_value do |real|
    old_local = "Media/Assets/#{real}".b
    abort "verify failed (#{path}): stale reference to #{real}" if out.include?(old_local) && !out.include?("Media/Assets/#{o[:to]}/#{real}".b)
  end
  pending << [path, out, touched]
end

unrefd = moving.values.reject { |r| counts[r].positive? }
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{moving.size} files -> Media/Assets/#{o[:to]}/"
puts "  #{moving.size - unrefd.size} referenced (#{counts.values.sum} references), #{unrefd.size} unreferenced"
puts "  #{pending.size} ProPresenter files to update:"
pending.each { |p, _, t| puts "    #{p.sub("#{o[:ws]}/", '')}  (#{t} fields)" }
exit if o[:dry]

FileUtils.mkdir_p(dest)
pending.each { |p, out, _| File.binwrite("#{p}.pptools-tmp", out) }
moving.each_value { |real| File.rename(File.join(assets, real), File.join(dest, real)) }
pending.each { |p, _, _| File.rename("#{p}.pptools-tmp", p) }
puts 'done'
