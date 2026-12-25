# ProPresenter protobuf toolkit: schema loader + lossless wire codec.
# Untouched nodes re-emit their original bytes; edited nodes re-encode.

module PB
  # ---------- .proto schema loader ----------
  Field = Struct.new(:name, :num, :type, :label)
  Msg   = Struct.new(:full, :fields_by_num, :fields_by_name)

  SCALARS = %w[double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64
               sfixed32 sfixed64 bool string bytes].freeze

  class Schema
    attr_reader :msgs, :enums

    def initialize(dir)
      @msgs = {}
      @enums = {}
      @pending = []
      Dir[File.join(dir, '*.proto')].sort.each { |f| parse_file(File.read(f)) }
      resolve
    end

    def msg(name)
      @msgs[name.to_s.sub(/\A\./, '')]
    end

    private

    def tokens(src)
      src = src.gsub(%r{//[^\n]*}, '').gsub(%r{/\*.*?\*/}m, '')
      src.scan(/"(?:\\.|[^"])*"|\.?[A-Za-z_][\w.]*|\d+|[{}\[\]();=<>,.-]/)
    end

    def parse_file(src)
      t = tokens(src)
      pkg = ''
      i = 0
      while i < t.size
        case t[i]
        when 'package' then pkg = t[i + 1]; i += 3
        when 'message' then i = parse_msg(t, i + 1, pkg)
        when 'enum'    then i = parse_enum(t, i + 1, pkg)
        when '{'       then i = skip_block(t, i)
        else i += 1
        end
      end
    end

    def skip_block(t, i)
      depth = 0
      loop do
        depth += 1 if t[i] == '{'
        depth -= 1 if t[i] == '}'
        i += 1
        return i if depth.zero?
      end
    end

    def skip_stmt(t, i)
      i += 1 until t[i] == ';' || t[i] == '{'
      t[i] == '{' ? skip_block(t, i) : i + 1
    end

    def parse_enum(t, i, scope)
      @enums[[scope, t[i]].reject(&:empty?).join('.')] = true
      skip_block(t, i + 1)
    end

    def parse_msg(t, i, scope)
      full = [scope, t[i]].reject(&:empty?).join('.')
      m = Msg.new(full, {}, {})
      @msgs[full] = m
      parse_body(t, i + 2, m, full)
    end

    def parse_body(t, i, m, full)
      until t[i] == '}'
        case t[i]
        when 'message' then i = parse_msg(t, i + 1, full)
        when 'enum' then i = parse_enum(t, i + 1, full)
        when 'oneof' then i = parse_body(t, i + 3, m, full)
        when 'option', 'reserved', 'extensions', 'extend' then i = skip_stmt(t, i)
        when ';' then i += 1
        when 'map'
          # map < K , V > name = N ;
          k, v, name, num = t[i + 2], t[i + 4], t[i + 6], t[i + 8].to_i
          entry = Msg.new("#{full}.__map_#{name}", {}, {})
          @msgs[entry.full] = entry
          add_field(entry, Field.new('key', 1, k, nil), full)
          add_field(entry, Field.new('value', 2, v, nil), full)
          add_field(m, Field.new(name, num, entry.full, :repeated), nil)
          i = skip_stmt(t, i)
        else
          label = nil
          if %w[repeated optional required].include?(t[i])
            label = t[i].to_sym
            i += 1
          end
          add_field(m, Field.new(t[i + 1], t[i + 3].to_i, t[i], label), full)
          i = skip_stmt(t, i)
        end
      end
      i + 1
    end

    def add_field(m, f, scope)
      m.fields_by_num[f.num] = f
      m.fields_by_name[f.name] = f
      @pending << [f, scope] if scope
    end

    def lookup(type, scope)
      return type if SCALARS.include?(type)
      return type.sub(/\A\./, '') if type.start_with?('.')
      parts = scope.split('.')
      parts.size.downto(0) do |n|
        cand = (parts[0, n] + [type]).join('.')
        return cand if @msgs[cand] || @enums[cand]
      end
      type
    end

    def resolve
      @pending.each { |f, scope| f.type = lookup(f.type, scope) }
    end
  end

  # ---------- wire codec ----------
  # Node: one field occurrence. raw = original bytes of the whole field (tag + payload).
  class Node
    attr_accessor :num, :wt, :tag_raw, :payload, :children, :raw, :dirty, :field
    def initialize(num, wt, tag_raw, payload, raw)
      @num, @wt, @tag_raw, @payload, @raw = num, wt, tag_raw, payload, raw
      @dirty = false
    end
  end

  Message = Struct.new(:type, :nodes)

  module_function

  def read_varint(buf, pos)
    v = 0
    shift = 0
    loop do
      raise 'truncated varint' if pos >= buf.bytesize
      b = buf.getbyte(pos)
      pos += 1
      v |= (b & 0x7f) << shift
      return [v, pos] if b < 0x80
      shift += 7
      raise 'varint too long' if shift > 70
    end
  end

  def varint(v)
    v += (1 << 64) if v.negative?
    out = ''.b
    loop do
      b = v & 0x7f
      v >>= 7
      return out << b.chr if v.zero?
      out << (b | 0x80).chr
    end
  end

  def new_stats
    { unknown: 0, unknown_where: Hash.new(0), nodes: 0 }
  end

  # Decode bytes as message `type` (nil = schema-less, no recursion).
  def decode(schema, buf, type, stats)
    m = type && schema.msg(type)
    nodes = []
    pos = 0
    while pos < buf.bytesize
      start = pos
      key, pos = read_varint(buf, pos)
      num, wt = key >> 3, key & 7
      raise 'bad field number' if num.zero?
      tag_end = pos
      case wt
      when 0 then _, pos = read_varint(buf, pos)
      when 1 then pos += 8
      when 5 then pos += 4
      when 2
        len, pos = read_varint(buf, pos)
        pos += len
      else raise "bad wire type #{wt}"
      end
      raise 'overrun' if pos > buf.bytesize
      n = Node.new(num, wt, buf.byteslice(start, tag_end - start),
                   buf.byteslice(tag_end, pos - tag_end), buf.byteslice(start, pos - start))
      stats[:nodes] += 1
      f = m && m.fields_by_num[num]
      n.field = f
      if m && f.nil?
        stats[:unknown] += 1
        stats[:unknown_where]["#{type}##{num}"] += 1
      end
      if wt == 2 && f && schema.msg(f.type)
        _, body_start = read_varint(n.payload, 0)
        n.children = decode(schema, n.payload.byteslice(body_start, n.payload.bytesize - body_start), f.type, stats)
      end
      nodes << n
    end
    Message.new(type, nodes)
  end

  # Re-encode. force: true rebuilds every length from children (proves the codec).
  def encode(msg, force: false)
    out = ''.b
    msg.nodes.each do |n|
      if n.children && (force || n.dirty)
        body = encode(n.children, force: force)
        out << n.tag_raw << varint(body.bytesize) << body
      elsif n.dirty
        out << n.tag_raw << n.payload
      else
        out << n.raw
      end
    end
    out
  end
end
