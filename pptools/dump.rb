# Print a decoded ProPresenter file as an indented field tree (structure, not slide text).
#
#   ruby dump.rb TYPE FILE [--grep NAME] [--depth N]
#
# Long strings and bytes are shortened; RTF slide text is never printed.
require_relative 'pbcodec'

type, file = ARGV.shift(2)
abort 'usage: dump.rb TYPE FILE [--grep NAME] [--depth N]' unless type && file
grep = nil
depth = 99
until ARGV.empty?
  a = ARGV.shift
  grep = ARGV.shift if a == '--grep'
  depth = ARGV.shift.to_i if a == '--depth'
end

schema = PB::Schema.new(File.join(__dir__, 'proto'))
doc = PB.decode(schema, File.binread(file), type, PB.new_stats)

def scalar(n)
  f = n.field
  case n.wt
  when 0
    v, = PB.read_varint(n.payload, 0)
    f && f.type == 'bool' ? (v == 1).to_s : v.to_s
  when 1 then n.payload.unpack1('E').round(4).to_s
  when 5 then n.payload.unpack1('e').round(4).to_s
  when 2
    _, b = PB.read_varint(n.payload, 0)
    s = n.payload.byteslice(b, n.payload.bytesize - b)
    return "<#{s.bytesize} bytes>" if f.nil? || f.type == 'bytes' || s.start_with?('{\rtf')
    s = s.force_encoding('UTF-8')
    s = s.scrub('?')
    s.size > 100 ? "#{s[0, 100].inspect}..." : s.inspect
  end
end

def show(msg, ind, depth, out)
  return if ind > depth
  msg.nodes.each do |n|
    name = n.field ? n.field.name : "##{n.num}"
    if n.children
      out << "#{'  ' * ind}#{name} {"
      show(n.children, ind + 1, depth, out)
      out << "#{'  ' * ind}}"
    else
      out << "#{'  ' * ind}#{name}: #{scalar(n)}"
    end
  end
end

lines = []
show(doc, 0, depth, lines)
if grep
  # print only blocks whose opening line contains the name, plus their contents
  i = 0
  while i < lines.size
    if lines[i].include?(grep)
      ind = lines[i][/\A */].size
      puts lines[i]
      i += 1
      while i < lines.size && lines[i][/\A */].size > ind
        puts lines[i]
        i += 1
      end
      puts lines[i] if i < lines.size && lines[i].strip == '}'
    end
    i += 1
  end
else
  puts lines
end
