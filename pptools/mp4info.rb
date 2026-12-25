# Read duration, size and frame rate from an MP4/MOV header (video track), no external tools.
module MP4
  module_function

  CONTAINERS = %w[moov trak mdia minf stbl].freeze

  # Yield [type, payload_start, payload_end] for boxes in [from, to).
  def boxes(io, from, to)
    pos = from
    while pos + 8 <= to
      io.seek(pos)
      size, type = io.read(8).unpack('Na4')
      header = 8
      if size == 1
        size = io.read(8).unpack1('Q>')
        header = 16
      elsif size.zero?
        size = to - pos
      end
      break if size < header
      yield type, pos + header, pos + size
      pos += size
    end
  end

  def info(path)
    File.open(path, 'rb') do |io|
      moov = nil
      boxes(io, 0, io.size) { |t, s, e| moov = [s, e] if t == 'moov' }
      return nil unless moov
      result = nil
      boxes(io, *moov) do |t, s, e|
        next unless t == 'trak'
        tr = { }
        walk = lambda do |a, b|
          boxes(io, a, b) do |bt, bs, be|
            case bt
            when 'tkhd'
              io.seek(bs)
              ver = io.read(1).unpack1('C')
              io.seek(be - 8)
              w, h = io.read(8).unpack('NN')
              tr[:w] = w / 65_536.0
              tr[:h] = h / 65_536.0
              tr[:ver] = ver
            when 'mdhd'
              io.seek(bs)
              ver = io.read(4).unpack1('C')
              if ver == 1
                io.read(16)
                tr[:scale], tr[:dur] = io.read(12).unpack('NQ>')
              else
                io.read(8)
                tr[:scale], tr[:dur] = io.read(8).unpack('NN')
              end
            when 'hdlr'
              # The media handler comes first; QuickTime-style files add a data handler in minf.
              io.seek(bs + 8)
              tr[:handler] ||= io.read(4)
            when 'stts'
              io.seek(bs + 4)
              n = io.read(4).unpack1('N')
              tr[:samples] = (0...n).sum { io.read(8).unpack1('N') }
            when 'avc1', 'hvc1', 'hev1', 'apcn', 'apch', 'ap4h' then tr[:codec] = bt
            when 'stsd'
              io.seek(bs + 8 + 4)
              tr[:codec] = io.read(4)
            end
            walk.call(bs, be) if CONTAINERS.include?(bt)
          end
        end
        walk.call(s, e)
        next unless tr[:handler] == 'vide'
        dur = tr[:dur].to_f / tr[:scale]
        result = { duration: dur.round(3), width: tr[:w].round, height: tr[:h].round,
                   fps: (tr[:samples] / dur).round(3), codec: tr[:codec] }
      end
      result
    end
  end
end

if $PROGRAM_NAME == __FILE__
  ARGV.each { |p| puts "#{File.basename(p)}: #{MP4.info(p).inspect}" }
end
