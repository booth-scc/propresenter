# List CoreMIDI ports, or send a Note On the way a ProPresenter MIDI macro does.
#
#   ruby midi.rb list
#   ruby midi.rb send NOTE [VELOCITY] [--ch N] [--port NAME]
#
# --port matches a destination by name (default "ProPresenter to Resolume"). Channel defaults to 1, velocity to 127.
require 'fiddle'

CM = Fiddle::Handle.new('/System/Library/Frameworks/CoreMIDI.framework/CoreMIDI')
CF = Fiddle::Handle.new('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
UTF8 = 0x08000100
P, I, L, U = Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT, Fiddle::TYPE_LONG, Fiddle::TYPE_LONG_LONG

def fn(lib, name, args, ret)
  Fiddle::Function.new(lib[name], args, ret)
end

NUM_SRC = fn(CM, 'MIDIGetNumberOfSources', [], L)
NUM_DST = fn(CM, 'MIDIGetNumberOfDestinations', [], L)
GET_SRC = fn(CM, 'MIDIGetSource', [L], I)
GET_DST = fn(CM, 'MIDIGetDestination', [L], I)
GET_STR = fn(CM, 'MIDIObjectGetStringProperty', [I, P, P], I)
CLIENT = fn(CM, 'MIDIClientCreate', [P, P, P, P], I)
OUT_PORT = fn(CM, 'MIDIOutputPortCreate', [I, P, P], I)
PKT_INIT = fn(CM, 'MIDIPacketListInit', [P], P)
PKT_ADD = fn(CM, 'MIDIPacketListAdd', [P, L, P, U, L, P], P)
SEND = fn(CM, 'MIDISend', [I, I, P], I)
CFSTR = fn(CF, 'CFStringCreateWithCString', [P, P, I], P)
CSTR = fn(CF, 'CFStringGetCString', [P, P, L, I], I)

def cfstr(s)
  CFSTR.call(nil, s, UTF8)
end

def name_of(obj)
  out = Fiddle::Pointer.malloc(8)
  return '?' unless GET_STR.call(obj, cfstr('displayName'), out).zero?
  buf = Fiddle::Pointer.malloc(256)
  CSTR.call(out.ptr, buf, 256, UTF8)
  buf.to_s
end

def dests
  Array.new(NUM_DST.call) { |i| GET_DST.call(i) }.map { |d| [d, name_of(d)] }
end

cmd = ARGV.shift
case cmd
when 'list'
  puts 'Sources (send MIDI):'
  NUM_SRC.call.times { |i| puts "  #{name_of(GET_SRC.call(i))}" }
  puts 'Destinations (receive MIDI):'
  dests.each { |_, n| puts "  #{n}" }
when 'send'
  ch = 1
  port = 'ProPresenter to Resolume'
  nums = []
  until ARGV.empty?
    a = ARGV.shift
    case a
    when '--ch' then ch = ARGV.shift.to_i
    when '--port' then port = ARGV.shift
    else nums << Integer(a)
    end
  end
  note, vel = nums[0], nums[1] || 127
  abort 'usage: midi.rb send NOTE [VELOCITY] [--ch N] [--port NAME]' unless note
  abort 'note and velocity must be 0-127, channel 1-16' unless (0..127).cover?(note) && (0..127).cover?(vel) && (1..16).cover?(ch)
  dest, dname = dests.find { |_, n| n.downcase.include?(port.downcase) }
  abort "No MIDI destination matching #{port.inspect}. Is the IAC Driver online in Audio MIDI Setup?" unless dest

  client = Fiddle::Pointer.malloc(4)
  outp = Fiddle::Pointer.malloc(4)
  CLIENT.call(cfstr('pptools'), nil, nil, client)
  OUT_PORT.call(client[0, 4].unpack1('L'), cfstr('pptools out'), outp)
  list = Fiddle::Pointer.malloc(1024)
  pkt = PKT_INIT.call(list)
  PKT_ADD.call(list, 1024, pkt, 0, 3, [0x8F + ch, note, vel].pack('C3'))
  rc = SEND.call(outp[0, 4].unpack1('L'), dest, list)
  abort "MIDISend failed (#{rc})" unless rc.zero?
  sleep 0.1 # let CoreMIDI deliver before the process exits
  puts "Sent Note On ch #{ch} note #{note} vel #{vel} to #{dname}"
else
  abort 'usage: midi.rb list | send NOTE [VELOCITY] [--ch N] [--port NAME]'
end
