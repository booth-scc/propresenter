# Read-only: print a Markdown map of a Lightkey project (patch, presets with their values,
# cues, control panels, MIDI/DMX bindings).
#
#   ruby lightkey_map.rb PROJECT.lightkeyproj [--json]
#
# The project is an NSKeyedArchiver binary plist; plutil converts it to XML, UIDs/data/NaN are
# rewritten as tagged strings, and plutil converts that to JSON. Presets keep their values in a
# nested binary plist (fpStore) keyed by fixture UUID.
require 'json'
require 'base64'
require 'tmpdir'

path = ARGV.find { |a| !a.start_with?('--') } or abort 'usage: ruby lightkey_map.rb PROJECT.lightkeyproj [--json]'
want_json = ARGV.include?('--json')

def plist_json(file)
  xml = IO.popen(['plutil', '-convert', 'xml1', '-o', '-', file], &:read).force_encoding('UTF-8')
  xml = xml.gsub(%r{<dict>\s*<key>CF\$UID</key>\s*<integer>(\d+)</integer>\s*</dict>}, '<string>@UID:\1</string>')
           .gsub(%r{<data>\s*(.*?)\s*</data>}m) { "<string>@DATA:#{Regexp.last_match(1).gsub(/\s+/, '')}</string>" }
           .gsub('<real>nan</real>', '<string>NaN</string>')
  Dir.mktmpdir do |d|
    File.write(File.join(d, 'p.xml'), xml)
    JSON.parse(IO.popen(['plutil', '-convert', 'json', '-o', '-', File.join(d, 'p.xml')], &:read).force_encoding('UTF-8'))
  end
end

def data_plist(b64)
  Dir.mktmpdir do |d|
    f = File.join(d, 'n.plist')
    File.binwrite(f, Base64.decode64(b64))
    plist_json(f)
  end
end

P = plist_json(path)
O = P['$objects']
def g(v)
  v.is_a?(String) && v.start_with?('@UID:') ? O[v[5..].to_i] : v
end
def cls(o)
  o.is_a?(Hash) && o['$class'] ? g(o['$class'])['$classname'] : nil
end
def str(v)
  v = g(v)
  return nil if v == '$null'
  v.is_a?(Hash) ? v['NS.string'] : v
end
def arr(v)
  (g(v) || {})['NS.objects'].to_a.map { |x| g(x) }
end
def uuid(v)
  h = Base64.decode64(g(v)['NS.uuidbytes'].sub('@DATA:', '')).unpack1('H*').upcase
  [h[0, 8], h[8, 4], h[12, 4], h[16, 4], h[20, 12]].join('-')
end
def dict(v)
  v = g(v)
  v['NS.keys'].map { |k| str(k) }.zip(v['NS.objects'].map { |x| g(x) }).to_h
end
def of(c)
  O.select { |o| cls(o) == c }
end

# Patch
profiles = of('LXFixtureProfile').to_h { |p| [uuid(p['UUID']), p] }
fixtures = of('LXDMXFixture').map do |f|
  p = profiles[uuid(f['fixtureProfileUUID'])]
  pers = arr(p['personalities'])[f['personalityIndex']]
  { name: str(f['shortName']), uuid: uuid(f['UUID']), address: f['address'] + 1, instances: f['instanceCount'],
    profile: "#{str(p['manufacturer'])} #{str(p['name'])}", mode: str(pers['customName']), footprint: pers['footprint'] }
end
fx_by_uuid = fixtures.to_h { |f| [f[:uuid], f] }
uni = of('LXDMXUniverse').first

# Presets
# color is packed 16 bits per channel (R<<32 | G<<16 | B); show as #RRGGBB
def fmt_val(k, v)
  return '#' + [32, 16, 0].map { |s| format('%02X', (v[0] >> s & 0xFFFF) >> 8) }.join if k == 'color' && v.is_a?(Array) && v.size == 1
  case v
  when Numeric then v.between?(0, 1) && k != 'shutterState' ? "#{(v * 100).round}%" : v.to_s
  when Hash then v.map { |x, y| "#{x}=#{fmt_val(x, y)}" }.join(',')
  when Array then '[' + v.map { |x| fmt_val(k, x) }.join(',') + ']'
  else v.to_s
  end
end

SKIP_KEYS = %w[xfadeToColor].freeze

def fmt_container(c)
  c.reject { |k, _| SKIP_KEYS.include?(k) }.sort.map { |k, v| "#{k} #{fmt_val(k, v)}" }.join(', ')
end

# fixture name => value string, then fixtures sharing a value are joined ("F2, F3: intensity 54%")
def preset_values(p, fx_by_uuid)
  fp = str(p['fpStore'])
  return {} unless fp.is_a?(String) && fp.start_with?('@DATA:')
  per_fx = data_plist(fp[6..])['umbrellaContainers'].map do |fu, c|
    segs = c['segmentContainers'].to_a.reject(&:empty?).map { |s| fmt_container(s) }.uniq
    segs << fmt_container(c['fixtureContainer']) unless c['fixtureContainer'].to_h.empty?
    [fx_by_uuid.dig(fu, :name) || fu[0, 8], segs.reject(&:empty?).join(' / ').then { |s| s.empty? ? '(no values)' : s }]
  end
  sort_key = ->(n) { [n[/\D+/].to_s, n[/\d+/].to_i] }
  per_fx.group_by(&:last).map { |v, fs| [fs.map(&:first).sort_by(&sort_key).join(', '), v] }
        .sort_by { |names, _| sort_key.call(names) }.to_h
end

presets = {}
tree = lambda do |n, path|
  name = str(n['name'])
  if cls(n) == 'LXPreset'
    presets[O.index(n)] = { name: name, group: path.join(' / '), values: preset_values(n, fx_by_uuid) }
  end
  sub = cls(n) == 'LXRootPresetGroup' ? path : path + [name]
  arr(n['childNodes']).each { |k| tree.call(k, sub) }
end
tree.call(g(P['$top']['rootPresetGroup']), [])
groups = of('LXPresetGroup').to_h { |gr| [str(gr['name']), gr['presetsAreMutuallyExclusive']] }

# Cues, panels
cues = of('LXCue').map do |c|
  { idx: O.index(c), uuid: uuid(c['UUID']), name: str(c['name']),
    presets: arr(c['presets']).map { |p| str(p['name']).sub('#####CueAdHocPreset#####', '(ad-hoc)') },
    fade_in: c['fadeInDuration'], fade_out: c['fadeOutDuration'], startup: c['activateAtStartup'] }
end
cue_by_uuid = cues.to_h { |c| [c[:uuid], c] }
panels = of('LXControlPanel').map do |pn|
  items = arr(pn['items']).map do |it|
    case cls(it)
    when 'LXCpanButton'
      c = g(it['cue'])
      "#{str(c['name'])}#{it['type'] == 1 ? ' (fader)' : ''}"
    when 'LXTextCanvasItem' then "label: #{str(g(it['contents'])['NSString'] || g(it['contents'])) rescue 'label'}"
    when 'LXCpanCuelist' then "cue list (#{arr(g(it['rootCueGroup'])['childNodes']).size} cues)"
    else cls(it)
    end
  end
  panel_cues = arr(pn['items']).select { |it| cls(it) == 'LXCpanButton' }.map { |it| O.index(g(it['cue'])) }
  panel_cues.each { |i| cues.find { |c| c[:idx] == i }[:panel] = str(pn['name']) }
  { name: str(pn['name']), items: items }
end

# Bindings
bindings = of('LXBindingsCategory').flat_map do |cat|
  conf = g(cat['currentConfiguration'])
  arr(conf['bindings']).map do |b|
    t = g(b['trigger'])
    act = dict(g(b['action'])['params']).transform_values { |v| v.is_a?(Hash) && cls(v) == 'NSUUID' ? uuid(v) : str(v) }
    trig = case cls(t)
           when 'LXMIDITrigger' then "MIDI #{str(t['endpointName'])} ch#{t['channel'] + 1} note #{t['note']}"
           when 'LXDMXTrigger' then "DMX in U#{t['universeIndex']} ch#{t['channel'] + 1}"
           else cls(t)
           end
    target = act['cueUUID'] && cue_by_uuid[act['cueUUID']]
    { trigger: trig, action: act['type'] || '(none)',
      cue: target && "#{target[:name]} [#{target[:panel]}]", behavior: act['activationBehavior'] }
  end
end

if want_json
  puts JSON.pretty_generate(fixtures: fixtures, presets: presets.values, cues: cues, panels: panels, bindings: bindings)
  exit
end

puts "# Lightkey map: #{File.basename(path, '.lightkeyproj')}", ''
puts "Universe #{uni['index']} → #{str(uni['lastKnownDeviceName'])}, #{fixtures.size} fixtures", ''
puts '## Patch', '', '| Fixture | DMX | Profile | Mode | Ch | Inst |', '|---|---|---|---|---|---|'
fixtures.sort_by { |f| f[:address] }.each do |f|
  last = f[:address] + f[:footprint] * f[:instances] - 1
  puts "| #{f[:name]} | #{f[:address]}#{last > f[:address] ? "–#{last}" : ''} | #{f[:profile]} | #{f[:mode] || '–'} | #{f[:footprint]} | #{f[:instances]} |"
end
puts '', '## Presets', ''
presets.values.group_by { |p| p[:group] }.each do |grp, ps|
  puts "### #{grp.empty? ? '(top level)' : grp}#{groups[grp] ? ' (mutually exclusive)' : ''}", ''
  ps.each do |p|
    puts "- **#{p[:name]}**" + (p[:values].empty? ? ' (empty)' : '')
    p[:values].each { |f, v| puts "  - #{f}: #{v}" }
  end
  puts
end
puts '## Cues', '', '| Panel | Cue | Presets | Fade in/out |', '|---|---|---|---|'
cues.each { |c| puts "| #{c[:panel] || '–'} | #{c[:name]} | #{c[:presets].join(' + ').then { |s| s.empty? ? '(none)' : s }} | #{c[:fade_in]}s / #{c[:fade_out]}s |" }
puts '', '## Control panels', ''
panels.each { |pn| puts "- **#{pn[:name]}**: #{pn[:items].join(', ')}" }
puts '', '## Bindings', '', '| Trigger | Action | Cue |', '|---|---|---|'
bindings.each { |b| puts "| #{b[:trigger]} | #{b[:action]} | #{b[:cue] || '–'} |" }
