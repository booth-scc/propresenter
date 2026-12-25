# Restyle the lyric text boxes in every presentation of a library (formatting only).
#
#   ruby song_style.rb [--dry-run] [--ws WS] [--library Songs] [--only "Song Name"]
#                      [--font PSNAME] [--size PT] [--color #RRGGBB] [--align ...] [--x N] [--y N] [--w N] [--h N]
#
# Slide text, line breaks, slide order, groups and arrangements are never changed; each box's
# text and line structure is compared before and after, and any difference stops the run.
# Quit ProPresenter before a real run.
require_relative 'ppstyle'

o = { dry: false, library: 'Songs', include_empty: true, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--library', '--only', '--font', '--color', '--align' then o[a[2..].to_sym] = ARGV.shift
  when '--size', '--x', '--y', '--w', '--h' then o[a[2..].to_sym] = Float(ARGV.shift)
  else abort "unknown option #{a}"
  end
end
abort 'nothing to change' if %i[font size color align x y w h].none? { |k| o[k] }
PS.prepare!(o)

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
files = Dir[File.join(o[:ws], 'Libraries', o[:library], '*.pro')].sort
files.select! { |f| File.basename(f, '.pro') == o[:only] } if o[:only]
abort "no presentations in #{o[:library]}" if files.empty?

pending = []
refused = []
files.each do |path|
  name = File.basename(path, '.pro')
  orig = File.binread(path)
  doc = PB.decode(schema, orig, 'rv.data.Presentation', PB.new_stats)
  boxes = 0
  PE.each_node(doc) do |n, chain|
    next unless n.children && n.field&.type == 'rv.data.Graphics.Element'
    begin
      boxes += 1 if PS.style_element(n, chain + [n], o) == :changed
    rescue RuntimeError => e
      refused << "#{name}: #{e.message}"
    end
  end
  pending << [path, name, orig, doc, boxes] if boxes.positive?
end
refused.uniq.each { |r| puts "  REFUSED: #{r}" }
abort 'some boxes were refused; nothing written' unless refused.empty?

# Verify every file before writing any of them.
results = pending.map { |path, name, orig, doc, boxes| [name, boxes, *PS.save!(schema, path, 'rv.data.Presentation', orig, doc, true)] }
results.each { |name, boxes, _, _| puts format('  %-42s %3d text boxes', name, boxes) }
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{pending.size} presentations, #{results.sum { |r| r[1] }} text boxes"
exit if o[:dry]
pending.each { |path, _, orig, doc, _| PS.save!(schema, path, 'rv.data.Presentation', orig, doc, false) }
puts 'done'
