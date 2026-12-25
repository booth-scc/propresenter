# Remove background media (motion backgrounds) from every Songs-library presentation in a
# library playlist, e.g. a conference or special-event worship set.
#
#   ruby clear_song_bg.rb [--dry-run] [--ws WS] --playlist "Conference Worship"
#
# Only background-layer media actions go; slides, lyrics, macros and foreground media stay.
# A song is skipped if any other top-level playlist also uses it. Backs up each changed file.
# Quit ProPresenter before a real run.
require 'fileutils'
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--playlist' then o[:playlist] = ARGV.shift.dup.force_encoding('UTF-8')
  else abort "unknown option #{a}"
  end
end
abort 'need --playlist' unless o[:playlist]
abort 'ProPresenter is running; quit it first' if !o[:dry] && system('pgrep -xq ProPresenter')

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
lib = PB.decode(schema, File.binread(File.join(o[:ws], 'Playlists', 'Library')), 'rv.data.PlaylistDocument', PB.new_stats)

# Item names under each top-level playlist (children of the root).
root = PE.dig(lib, 'root_node') or abort 'no root playlist'
tops = {}
PE.each_node(root) do |n, chain|
  next unless n.children && n.field&.type == 'rv.data.Playlist' && chain.count { |c| c.field&.type == 'rv.data.Playlist' }.zero?
  names = []
  PE.each_node(n.children) { |x, _| names << PE.get(x.children, 'name').unicode_normalize(:nfc) if x.children && x.field&.type == 'rv.data.PlaylistItem' }
  tops[PE.get(n.children, 'name')] = names
end
abort "no playlist #{o[:playlist]} (have: #{tops.keys.join(', ')})" unless tops[o[:playlist]]
others = tops.reject { |k, _| k == o[:playlist] }.values.flatten

songs = Dir.glob(File.join(o[:ws], 'Libraries', 'Songs', '*.pro')).map { |p| [File.basename(p, '.pro').force_encoding('UTF-8').unicode_normalize(:nfc), p] }.to_h
targets = tops[o[:playlist]].uniq.select { |n| songs[n] }
backup = File.expand_path("../backups/#{Time.now.strftime('%Y-%m-%d_%H%M%S')}_before-clear-song-bg", __dir__)

targets.each do |name|
  if others.include?(name)
    puts "  skip #{name}: also in another playlist"
    next
  end
  path = songs[name]
  orig = File.binread(path)
  doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)
  removed = 0
  PE.kids(doc, 'cues').each do |cn|
    PE.kids(cn.children, 'actions').each do |an|
      a = an.children
      next unless PE.get(a, 'type') == 2 && PE.get(PE.dig(a, 'media'), 'layer_type').zero?
      cn.children.nodes.delete(an)
      cn.dirty = true
      removed += 1
    end
  end
  next puts("  #{name}: no background") if removed.zero?
  unless o[:dry]
    FileUtils.mkdir_p(backup)
    FileUtils.cp(path, backup)
  end
  b = PS.save!(schema, path, 'rv.data.Presentation', orig, doc, o[:dry])
  puts "  #{o[:dry] ? 'DRY RUN: ' : ''}#{name}: #{removed} background(s) removed, #{b.join(' -> ')} bytes"
end
puts "backup: #{backup}" if !o[:dry] && Dir.exist?(backup)
