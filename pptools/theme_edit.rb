# Edit text boxes in a theme: font, size, color, alignment, position.
#
#   ruby theme_edit.rb [--dry-run] [--ws WS] --theme "Name" [--layout "Layout"] [--match-font NAME]
#                      [--font PSNAME] [--size PT] [--color #RRGGBB] [--align left|center|right|justify]
#                      [--x N] [--y N] [--w N] [--h N]
#
# Only text boxes that contain text are changed (empty shape boxes are skipped).
# Both the structured attributes and the RTF block are updated together; any box whose
# RTF has mixed fonts, sizes or colors is refused rather than guessed at.
# Quit ProPresenter before a real run.
require_relative 'ppstyle'

o = { dry: false, ws: File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter') }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--dry-run' then o[:dry] = true
  when '--ws' then o[:ws] = File.expand_path(ARGV.shift)
  when '--theme', '--layout', '--match-font', '--font', '--color', '--align' then o[a[2..].tr('-', '_').to_sym] = ARGV.shift
  when '--size', '--x', '--y', '--w', '--h' then o[a[2..].to_sym] = Float(ARGV.shift)
  else abort "unknown option #{a}"
  end
end
abort 'need --theme' unless o[:theme]
abort 'nothing to change' if %i[font size color align x y w h].none? { |k| o[k] }
PS.prepare!(o)

path = File.join(o[:ws], 'Themes', o[:theme], 'Theme')
abort "no theme #{o[:theme]}" unless File.file?(path)
PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
orig = File.binread(path)
doc = PB.decode(schema, orig, 'rv.data.Template.Document', PB.new_stats)

changed = 0
refused = []
PE.kids(doc, 'slides').each do |sn|
  lname = PE.get(sn.children, 'name')
  next if o[:layout] && lname != o[:layout]
  base_n = PE.kid(sn.children, 'base_slide')
  PE.kids(base_n.children, 'elements').each_with_index do |en, ei|
    eln = PE.kid(en.children, 'element') or next
    label = "#{lname} / box #{ei + 1} (#{PE.get(PE.dig(eln.children, 'text.attributes.font'), 'name')})"
    begin
      next unless PS.style_element(eln, [sn, base_n, en, eln], o) == :changed
      changed += 1
      puts "  changed: #{label}"
    rescue RuntimeError => e
      refused << "#{label}: #{e.message}"
    end
  end
end

refused.each { |r| puts "  REFUSED: #{r}" }
abort 'no matching text boxes' if changed.zero?
abort 'some boxes were refused; nothing written' unless refused.empty?
before, after = PS.save!(schema, path, 'rv.data.Template.Document', orig, doc, o[:dry])
puts "#{o[:dry] ? 'DRY RUN: ' : ''}#{changed} text boxes in \"#{o[:theme]}\"; theme file #{before} -> #{after} bytes"
puts 'done' unless o[:dry]
