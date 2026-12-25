# Rebuild a Lightkey project's MIDI bindings from the note map below (replaces all of them).
#
#   ruby lightkey_midi.rb [--dry-run] --in PROJECT [--out PROJECT] [--port "IAC Driver ProPresenter to Lightkey"]
#
# Channel 2 only: one note per look, sent by ProPresenter's "Lighting Looks" macros (lighting_macros.rb).
# Channel 1 belongs to Resolume (service and song cues) and is deliberately left unbound here.
# Cues are found by control panel + cue name. Writes a new file (default "<in> (MIDI).lightkeyproj")
# and never touches --in; open the result in Lightkey to use it. Run lightkey_map.rb to check.
require 'rexml/document'
require 'securerandom'
require 'base64'
require 'tmpdir'

CP = 'Control Panel'.freeze
HL = 'HOUSE LIGHTS'.freeze
# EXAMPLE map from the church that wrote this tool: replace it with your own panels and cues.
# [channel, note, panel, cue, activationBehavior]
MAP = [
  [2, 0, CP, 'Pre and Post Service'],
  [2, 1, CP, 'Sermon Look'],
  [2, 2, CP, 'Blue Look'],
  [2, 3, CP, 'Purple Look'],
  [2, 4, CP, 'Magenta Look'],
  [2, 5, CP, 'White/Orange'],
  [2, 6, CP, 'Sea Foam/Orange  Look'],
  [2, 7, CP, 'Deep Red'],
  [2, 8, CP, 'Deep Blue'],
  [2, 9, CP, 'Deep Purple'],
  [2, 10, CP, 'Deep Cyan'],
  [2, 11, CP, 'White'],
  [2, 20, CP, 'House Full'],
  [2, 21, CP, 'House Dim'],
  [2, 22, CP, 'Blackout', 0],
  [2, 23, CP, 'BUBBLES'],
  [2, 24, HL, 'Dark Look'],
  [2, 25, CP, 'House Medium'],
  [2, 26, CP, 'House Off']
].freeze
DEFAULT_BEHAVIOR = 2 # what Lightkey stored for the original look bindings

o = { in: nil, port: 'IAC Driver ProPresenter to Lightkey', dry: false }
until ARGV.empty?
  a = ARGV.shift
  case a
  when '--in' then o[:in] = File.expand_path(ARGV.shift)
  when '--out' then o[:out] = File.expand_path(ARGV.shift)
  when '--port' then o[:port] = ARGV.shift
  when '--dry-run' then o[:dry] = true
  else abort "unknown option #{a}"
  end
end
abort '--in PROJECT.lightkeyproj is required' unless o[:in]
o[:out] ||= o[:in].sub(/\.lightkeyproj\z/, ' (MIDI).lightkeyproj')
abort 'refusing to overwrite --in; pick another --out' if o[:out] == o[:in]

xml = Dir.mktmpdir { |d| system('plutil', '-convert', 'xml1', '-o', "#{d}/p.xml", o[:in], exception: true) && File.read("#{d}/p.xml") }
doc = REXML::Document.new(xml)
top = doc.root.elements['dict']
def dict_get(d, key)
  d.elements.each('key') { |k| return k.next_element if k.text == key }
  nil
end
OBJS = dict_get(top, '$objects')
OL = OBJS.elements.to_a
def uid(el)
  el && el.name == 'dict' && el.elements['key']&.text == 'CF$UID' ? el.elements['integer'].text.to_i : nil
end
def obj(el)
  OL[uid(el)]
end
def cls(d)
  c = dict_get(d, '$class')
  c ? dict_get(obj(c), '$classname').text : nil
end
def str(el)
  e = obj(el) || el
  e.name == 'string' ? e.text : dict_get(e, 'NS.string')&.text
end
def arr(el)
  dict_get(obj(el), 'NS.objects').elements.to_a.map { |x| obj(x) }
end
def uid_xml(i)
  "<dict><key>CF$UID</key><integer>#{i}</integer></dict>"
end

# cue UUID object index by [panel, cue name]
cues = {}
OL.each do |d|
  next unless d.name == 'dict' && cls(d) == 'LXControlPanel'
  pname = str(dict_get(d, 'name'))
  arr(dict_get(d, 'items')).each do |it|
    next unless cls(it) == 'LXCpanButton'
    cue = obj(dict_get(it, 'cue'))
    cues[[pname, str(dict_get(cue, 'name'))]] ||= uid(dict_get(cue, 'UUID'))
  end
end
missing = MAP.reject { |_, _, p, c| cues[[p, c]] }
abort "cues not found: #{missing.map { |m| "#{m[2]} / #{m[3]}" }.join(', ')}" unless missing.empty?

# MIDI bindings configuration, plus class/key UIDs borrowed from an existing binding
cat = OL.find { |d| d.name == 'dict' && cls(d) == 'LXBindingsCategory' && str(dict_get(d, 'identifier')) == 'LXMIDIBindingsCategory' }
conf = obj(dict_get(cat, 'currentConfiguration'))
list = obj(dict_get(conf, 'bindings'))
old = arr(dict_get(conf, 'bindings'))
sample = old.find { |b| dict_get(obj(dict_get(obj(dict_get(b, 'action')), 'params')), 'NS.keys').elements.size == 3 }
abort 'no existing MIDI cue binding to copy classes from' unless sample
trig = obj(dict_get(sample, 'trigger'))
params = obj(dict_get(obj(dict_get(sample, 'action')), 'params'))
pkeys = dict_get(params, 'NS.keys').elements.to_a.map { |k| [str(k), uid(k)] }.to_h
pvals = dict_get(params, 'NS.keys').elements.to_a.zip(dict_get(params, 'NS.objects').elements.to_a).map { |k, v| [str(k), v] }.to_h
C = {
  binding: uid(dict_get(sample, '$class')), uuid: uid(dict_get(obj(dict_get(sample, 'UUID')), '$class')),
  trigger: uid(dict_get(trig, '$class')), action: uid(dict_get(obj(dict_get(sample, 'action')), '$class')),
  dict: uid(dict_get(params, '$class'))
}.freeze
toggle = uid(pvals['type'])
abort "sample action isn't ToggleCue" unless str(pvals['type']) == 'ToggleCue'

new_objs = []
add = ->(x) { new_objs << x; OL.size + new_objs.size - 1 }
uuid_obj = ->(bytes) { add.call("<dict><key>$class</key>#{uid_xml(C[:uuid])}<key>NS.uuidbytes</key><data>#{Base64.strict_encode64(bytes)}</data></dict>") }
port = add.call("<string>#{REXML::Text.normalize(o[:port])}</string>")
ints = Hash.new { |h, v| h[v] = add.call("<integer>#{v}</integer>") }

ids = MAP.map do |ch, note, p, c, beh|
  t = add.call("<dict><key>$class</key>#{uid_xml(C[:trigger])}<key>channel</key><integer>#{ch - 1}</integer>" \
               "<key>commandType</key><integer>159</integer><key>endpointName</key>#{uid_xml(port)}" \
               "<key>feedbackType</key><integer>0</integer><key>note</key><integer>#{note}</integer>" \
               '<key>onOff</key><false/><key>shift</key><integer>0</integer><key>triggerType</key><integer>0</integer></dict>')
  cue_uuid = Base64.decode64(dict_get(OL[cues[[p, c]]], 'NS.uuidbytes').text)
  pd = add.call("<dict><key>$class</key>#{uid_xml(C[:dict])}<key>NS.keys</key><array>" +
                %w[type cueUUID activationBehavior].map { |k| uid_xml(pkeys.fetch(k)) }.join +
                "</array><key>NS.objects</key><array>#{uid_xml(toggle)}#{uid_xml(uuid_obj.call(cue_uuid))}" \
                "#{uid_xml(ints[beh || DEFAULT_BEHAVIOR])}</array></dict>")
  act = add.call("<dict><key>$class</key>#{uid_xml(C[:action])}<key>params</key>#{uid_xml(pd)}</dict>")
  bu = uuid_obj.call([SecureRandom.uuid.delete('-')].pack('H*'))
  add.call("<dict><key>$class</key>#{uid_xml(C[:binding])}<key>UUID</key>#{uid_xml(bu)}" \
           "<key>action</key>#{uid_xml(act)}<key>trigger</key>#{uid_xml(t)}</dict>")
end

puts "#{File.basename(o[:in])}: #{old.size} MIDI bindings -> #{ids.size}, port #{o[:port].inspect}"
MAP.each { |ch, note, p, c, beh| puts format('  ch %d note %3d  %-22s [%s]%s', ch, note, c, p, beh ? " behavior #{beh}" : '') }
exit if o[:dry]

new_objs.each { |x| OBJS.add_element(REXML::Document.new(x).root) }
arr_el = dict_get(list, 'NS.objects')
arr_el.elements.to_a.each { |e| arr_el.delete_element(e) }
ids.each { |i| arr_el.add_element(REXML::Document.new(uid_xml(i)).root) }

Dir.mktmpdir do |d|
  File.write("#{d}/p.xml", doc.to_s)
  system('plutil', '-convert', 'binary1', '-o', o[:out], "#{d}/p.xml", exception: true)
end
puts "wrote #{o[:out]}"
