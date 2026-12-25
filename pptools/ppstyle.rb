# Text box styling shared by theme_edit.rb and song_style.rb.
# Changes formatting only: font, size, color, alignment, position. Never text or line breaks.
require 'open3'
require_relative 'ppedit'

module PS
  ALIGN = { 'left' => [0, 'ql'], 'right' => [1, 'qr'], 'center' => [2, 'qc'], 'justify' => [3, 'qj'] }.freeze

  module_function

  # Parse --font/--size/--color/--align/--x/--y/--w/--h style options into o (mutates).
  def prepare!(o)
    abort "bad --align #{o[:align]}" if o[:align] && !ALIGN[o[:align]]
    if o[:color]
      m = o[:color].match(/\A#?([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})\z/) or abort "bad --color #{o[:color]}"
      o[:rgb] = m.captures.map(&:hex)
    end
    o[:font_info] = resolve_font(o[:font]) if o[:font]
    o
  end

  # Resolve a font through macOS so only installed fonts are ever written.
  def resolve_font(name)
    js = "ObjC.import('AppKit');var f=$.NSFont.fontWithNameSize(#{name.inspect},12);" \
         "if(f.isNil()){''}else{var t=$.NSFontManager.sharedFontManager.traitsOfFont(f);" \
         "[f.fontName.js,f.familyName.js,(t&2)?1:0,(t&1)?1:0].join('|')}"
    out, = Open3.capture2('osascript', '-l', 'JavaScript', '-e', js)
    ps, fam, bold, ital = out.strip.split('|')
    abort "font not installed: #{name}" if ps.nil? || ps.empty?
    abort "font #{name} resolves to #{ps}; use that exact name" unless ps == name
    { name: ps, family: fam, bold: bold == '1', italic: ital == '1' }
  end

  def rtf_body(rtf)
    rtf.sub(/\{\\fonttbl.*?\}/m, '').sub(/\{\\colortbl.*?\}/m, '').sub(/\{\\\*\\expandedcolortbl.*?\}/m, '')
  end

  # The visible text with its line structure, used to prove an edit changed formatting only.
  def rtf_text(rtf)
    rtf_body(rtf).split(/\\\n|\\par\b|\\line\b/).map { |l| l.gsub(/\\[a-z]+-?\d* ?|\\[^a-z]|[{}\r\n]/, '').strip }
  end

  def rtf_text_chars(rtf)
    rtf_text(rtf).join.size
  end

  # lenient: for empty boxes, skip formatting codes that are absent instead of refusing.
  def edit_rtf(rtf, o, lenient: false)
    r = rtf.dup
    fonts = r[/\{\\fonttbl(.*?)\}/m, 1]
    entries = fonts ? fonts.scan(/\\f\d+[^;]*;/) : []
    if o[:font_info] && (!lenient || entries.size == 1)
      raise 'no font table' unless fonts
      raise "mixed fonts (#{entries.size})" unless entries.size == 1
      r.sub!(/(\{\\fonttbl\\f\d+\\f\w+\\fcharset\d+ )[^;]+;/) { "#{Regexp.last_match(1)}#{o[:font_info][:name]};" } or raise 'font table format'
      # Bold/italic flags live in the body, after the font table.
      tbl_end = r.index('}', r.index('{\\fonttbl')) + 1
      head, body = r[0...tbl_end], r[tbl_end..]
      body.gsub!(/\\b0?(?=[\\ \n])/, '')
      body.gsub!(/\\i0?(?=[\\ \n])/, '')
      flags = (o[:font_info][:bold] ? '\\b' : '') + (o[:font_info][:italic] ? '\\i' : '')
      unless flags.empty?
        found = body.sub!(/\\f0(?=[\\ \n])/) { "\\f0#{flags}" }
        raise 'no \\f0 in body' unless found || lenient
      end
      r = head + body
    end
    if o[:size]
      sizes = r.scan(/\\fs(\d+)/).flatten.uniq
      raise "mixed sizes #{sizes.join(',')}" if sizes.size > 1
      raise 'no size in RTF' if sizes.empty? && !lenient
      r.gsub!(/\\fs\d+/, "\\fs#{(o[:size] * 2).round}")
    end
    if o[:rgb]
      refs = r.scan(/\\cf(\d+)/).flatten.uniq
      raise "mixed colors #{refs.join(',')}" if refs.size > 1
      raise 'no color in RTF' if refs.empty?
      idx = refs.first.to_i
      r.sub!(/\{\\colortbl(.*?)\}/m) do
        e = Regexp.last_match(1).split(';', -1)
        raise 'color index out of range' if idx >= e.size
        rr, gg, bb = o[:rgb]
        e[idx] = "\\red#{rr}\\green#{gg}\\blue#{bb}"
        "{\\colortbl#{e.join(';')}}"
      end
      r.sub!(/\{\\\*\\expandedcolortbl(.*?)\}/m) do
        e = Regexp.last_match(1).split(';', -1)
        rr, gg, bb = o[:rgb].map { |v| (v / 255.0 * 100_000).round }
        e[idx] = "\\cssrgb\\c#{rr}\\c#{gg}\\c#{bb}" if idx < e.size
        "{\\*\\expandedcolortbl#{e.join(';')}}"
      end
    end
    r.gsub!(/\\q[lrcj](?=[\\ \n])/, "\\#{ALIGN[o[:align]][1]}") if o[:align]
    raise 'text or line breaks would change' unless rtf_text(r) == rtf_text(rtf)
    r
  end

  def set_font(msg, fi, chain)
    PE.set(msg, 'name', fi[:name], chain)
    PE.set(msg, 'family', fi[:family], chain)
    PE.set(msg, 'bold', fi[:bold], chain)
    PE.set(msg, 'italic', fi[:italic], chain)
  end

  # Style one Graphics.Element node. `chain` is the ancestor nodes down to and including eln.
  # Returns :skipped for boxes without text, otherwise :changed (raises RuntimeError to refuse).
  def style_element(eln, chain, o)
    el = eln.children
    textn = PE.kid(el, 'text') or return :skipped
    text = textn.children
    rtfn = PE.kid(text, 'rtf_data') or return :skipped
    rtf = PE.scalar(rtfn).dup.force_encoding('BINARY')
    empty = rtf_text_chars(rtf).zero?
    # Empty boxes are shapes in themes; in songs they are blank lyric slides (o[:include_empty]).
    return :skipped if empty && !o[:include_empty]
    return :skipped if o[:match_font] && PE.get(PE.dig(text, 'attributes.font'), 'name') != o[:match_font]

    tc = chain + [textn]
    PE.set(text, 'rtf_data', edit_rtf(rtf, o, lenient: empty), tc)
    attrs_n = PE.kid(text, 'attributes')
    if attrs_n
      attrs = attrs_n.children
      ac = tc + [attrs_n]
      if o[:font_info]
        fn, fm = PE.ensure_msg(attrs, 'font', ac)
        set_font(fm, o[:font_info], ac + [fn])
      end
      if o[:size]
        fn, fm = PE.ensure_msg(attrs, 'font', ac)
        PE.set(fm, 'size', o[:size], ac + [fn])
      end
      if o[:rgb]
        cn, cm = PE.ensure_msg(attrs, 'text_solid_fill', ac)
        %w[red green blue].each_with_index { |c, i| PE.set(cm, c, (o[:rgb][i] / 255.0).round(4), ac + [cn]) }
        PE.set(cm, 'alpha', 1.0, ac + [cn])
      end
      if o[:align]
        pn, pm = PE.ensure_msg(attrs, 'paragraph_style', ac)
        PE.set(pm, 'alignment', ALIGN[o[:align]][0], ac + [pn])
      end
      # Keep the per-range "original font" copies in step with the base font.
      PE.kids(attrs, 'custom_attributes').each do |can|
        ofn = PE.kid(can.children, 'original_font') or next
        cc = ac + [can, ofn]
        set_font(ofn.children, o[:font_info], cc) if o[:font_info]
        PE.set(ofn.children, 'size', o[:size], cc) if o[:size]
      end
    end
    if %i[x y w h].any? { |k| o[k] }
      bn, bm = PE.ensure_msg(el, 'bounds', chain)
      bc = chain + [bn]
      on, om = PE.ensure_msg(bm, 'origin', bc)
      zn, zm = PE.ensure_msg(bm, 'size', bc)
      PE.set(om, 'x', o[:x], bc + [on]) if o[:x]
      PE.set(om, 'y', o[:y], bc + [on]) if o[:y]
      PE.set(zm, 'width', o[:w], bc + [zn]) if o[:w]
      PE.set(zm, 'height', o[:h], bc + [zn]) if o[:h]
    end
    :changed
  end

  # Write a decoded document back after proving it rebuilds cleanly.
  def save!(schema, path, type, orig, doc, dry)
    out = PB.encode(doc)
    st = PB.new_stats
    re = PB.decode(schema, out, type, st)
    abort "verify failed (#{path}): rebuild mismatch" unless PB.encode(re, force: true) == out
    abort "verify failed (#{path}): #{st[:unknown]} unknown fields" unless st[:unknown].zero?
    return [orig.bytesize, out.bytesize] if dry
    File.binwrite("#{path}.pptools-tmp", out)
    File.rename("#{path}.pptools-tmp", path)
    [orig.bytesize, out.bytesize]
  end
end
