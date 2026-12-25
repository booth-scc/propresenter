# Read-only report of every theme: slide layouts, text boxes, fonts, sizes, colors, positions.
#
#   ruby themes.rb [--ws WORKSPACE] [THEME NAME ...]
require_relative 'ppedit'

ws = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter')
names = []
until ARGV.empty?
  a = ARGV.shift
  a == '--ws' ? ws = File.expand_path(ARGV.shift) : names << a
end

PB::Schema.instance = schema = PB::Schema.new(File.join(__dir__, 'proto'))
ALIGN = { 0 => 'left', 1 => 'right', 2 => 'center', 3 => 'justify', 4 => 'natural' }.freeze
CAPS = { 0 => '', 1 => ' ALL CAPS', 2 => ' Small Caps', 3 => ' Title Case', 4 => ' Start Case' }.freeze

files = Dir.glob(File.join(ws, 'Themes', '**', 'Theme')).sort
files.select! { |f| names.any? { |n| f.include?("/Themes/#{n}/") } } unless names.empty?

files.each do |path|
  theme = path.sub(%r{\A.*/Themes/}, '').sub(%r{/Theme\z}, '')
  doc = PB.decode(schema, File.binread(path), 'rv.data.Template.Document', PB.new_stats)
  slides = PE.kids(doc, 'slides')
  puts "\n#{theme}  (#{slides.size} layouts)"
  slides.each do |sn|
    s = sn.children
    base = PE.dig(s, 'base_slide')
    size = PE.dig(base, 'size')
    bg = PE.rgba(PE.dig(base, 'background_color'))
    puts "  #{PE.get(s, 'name')}  [#{PE.get(size, 'width').round}x#{PE.get(size, 'height').round}#{bg ? ", bg #{PE.hex(bg)}" : ''}]"
    PE.kids(base, 'elements').each do |en|
      el = PE.dig(en.children, 'element')
      next unless el
      b = PE.dig(el, 'bounds')
      o = PE.dig(b, 'origin')
      z = PE.dig(b, 'size')
      pos = "x#{PE.get(o, 'x').round} y#{PE.get(o, 'y').round} #{PE.get(z, 'width').round}x#{PE.get(z, 'height').round}"
      attrs = PE.dig(el, 'text.attributes')
      fill = PE.dig(el, 'fill')
      fill_s = fill && PE.get(fill, 'enable') ? " box #{PE.hex(PE.rgba(PE.dig(fill, 'color')))}" : ''
      if attrs
        font = PE.dig(attrs, 'font')
        para = PE.dig(attrs, 'paragraph_style')
        color = PE.hex(PE.rgba(PE.dig(attrs, 'text_solid_fill')))
        line = PE.get(para, 'line_height_multiple')
        puts format('    text  %-22s %5.1fpt  %-7s %-7s%s  %s%s%s',
                    PE.get(font, 'name'), PE.get(font, 'size'), color,
                    ALIGN[PE.get(para, 'alignment')] || '?', line && line > 0 ? " lh#{line.round(2)}" : '',
                    pos, fill_s, CAPS[PE.get(attrs, 'capitalization')] || '')
      else
        puts "    shape #{PE.get(el, 'name')}  #{pos}#{fill_s}"
      end
    end
  end
end
