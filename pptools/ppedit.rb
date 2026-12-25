# Helpers for reading and editing decoded ProPresenter messages in place.
require_relative 'pbcodec'

module PE
  module_function

  # Child nodes of a message by field name.
  def kids(msg, name)
    msg.nodes.select { |n| n.field&.name == name }
  end

  def kid(msg, name)
    kids(msg, name).first
  end

  # Follow a dotted path of single fields; returns the message at the end or nil.
  def dig(msg, path)
    path.split('.').reduce(msg) { |m, name| m && (n = kid(m, name)) && n.children }
  end

  def scalar(node)
    return nil unless node
    f = node.field
    case node.wt
    when 0
      v, = PB.read_varint(node.payload, 0)
      f.type == 'bool' ? v == 1 : v
    when 1 then node.payload.unpack1('E')
    when 5 then node.payload.unpack1('e')
    when 2
      _, b = PB.read_varint(node.payload, 0)
      s = node.payload.byteslice(b, node.payload.bytesize - b)
      f.type == 'string' ? s.force_encoding('UTF-8') : s
    end
  end

  # Read a scalar field, applying proto3 defaults for absent fields.
  def get(msg, name)
    return nil unless msg
    n = kid(msg, name)
    return scalar(n) if n
    f = PB::Schema.instance.msg(msg.type)&.fields_by_name&.[](name)
    return nil unless f
    case f.type
    when 'string' then ''
    when 'bool' then false
    when 'double', 'float' then 0.0
    else 0
    end
  end

  def encode_scalar(f, value)
    case f.type
    when 'double' then [1, [value.to_f].pack('E')]
    when 'float' then [5, [value.to_f].pack('e')]
    when 'string', 'bytes'
      b = value.to_s.b
      [2, PB.varint(b.bytesize) + b]
    when 'bool' then [0, PB.varint(value ? 1 : 0)]
    else [0, PB.varint(value.to_i)]
    end
  end

  def default?(f, value)
    case f.type
    when 'string', 'bytes' then value.to_s.empty?
    when 'bool' then !value
    else value.to_f.zero?
    end
  end

  # Set a scalar field on `msg` (held by `holder_chain`, outermost first).
  # Defaults are removed rather than written, as proto3 does.
  def set(msg, name, value, holder_chain)
    f = PB::Schema.instance.msg(msg.type).fields_by_name[name] or raise "no field #{msg.type}.#{name}"
    raise "#{name} is a message field" if PB::Schema.instance.msg(f.type)
    existing = kids(msg, name)
    raise "#{name} is repeated" if existing.size > 1
    if default?(f, value)
      msg.nodes.delete(existing.first) if existing.first
    else
      wt, payload = encode_scalar(f, value)
      tag = PB.varint((f.num << 3) | wt)
      n = existing.first
      if n
        n.wt = wt
        n.tag_raw = tag
        n.payload = payload
        n.dirty = true
      else
        n = PB::Node.new(f.num, wt, tag, payload, tag + payload)
        n.field = f
        n.dirty = true
        insert_in_order(msg, n)
      end
    end
    holder_chain.each { |h| h.dirty = true }
  end

  # Ensure a message-typed child exists; returns [node, its message].
  def ensure_msg(msg, name, holder_chain)
    n = kid(msg, name)
    return [n, n.children] if n
    f = PB::Schema.instance.msg(msg.type).fields_by_name[name] or raise "no field #{msg.type}.#{name}"
    tag = PB.varint((f.num << 3) | 2)
    n = PB::Node.new(f.num, 2, tag, PB.varint(0), tag + PB.varint(0))
    n.field = f
    n.children = PB::Message.new(f.type, [])
    n.dirty = true
    insert_in_order(msg, n)
    holder_chain.each { |h| h.dirty = true }
    [n, n.children]
  end

  # Keep field-number order, which is how ProPresenter writes files.
  def insert_in_order(msg, node)
    idx = msg.nodes.index { |x| x.num > node.num } || msg.nodes.size
    msg.nodes.insert(idx, node)
  end

  # Walk every node; yields (node, chain of ancestor nodes, outermost first).
  def each_node(msg, chain = [], &blk)
    msg.nodes.each do |n|
      blk.call(n, chain)
      each_node(n.children, chain + [n], &blk) if n.children
    end
  end

  def rgba(color_msg)
    return nil unless color_msg
    %w[red green blue alpha].map { |c| get(color_msg, c) }
  end

  def hex(c)
    return '-' unless c
    r, g, b, a = c
    s = format('#%02X%02X%02X', (r * 255).round, (g * 255).round, (b * 255).round)
    a < 0.999 ? "#{s} @#{(a * 100).round}%" : s
  end
end

module PB
  class Schema
    class << self
      attr_accessor :instance
    end
  end
end
