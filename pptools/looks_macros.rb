# Read-only: list audience looks (per-screen layers) and macros (collections, actions).
#
#   ruby looks_macros.rb [looks|macros]
require_relative 'ppedit'

CONF = File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter/Configuration')
schema = PB::Schema.new(File.join(__dir__, 'proto'))
PB::Schema.instance = schema
want = ARGV[0]

def uuid(msg, name)
  PE.get(PE.dig(msg, name), 'string')
end

def ref_name(msg)
  return nil unless msg
  PE.get(msg, 'parameter_name')
end

ws = PB.decode(schema, File.binread(File.join(CONF, 'Workspace')), 'rv.data.ProPresenterWorkspace', PB.new_stats)
screens = {}
PE.kids(ws, 'pro_screens').each do |n|
  s = n.children
  screens[uuid(s, 'uuid')] = PE.get(s, 'name')
end
masks = {}
PE.kids(ws, 'masks').each { |n| masks[uuid(n.children, 'base_slide.uuid')] = PE.get(n.children, 'name') }
masks.delete('')

LAYERS = [%w[live_video_enabled Video], %w[presentation_background_enabled Bkg], %w[presentation_foreground_enabled Slide],
          %w[announcements_enabled Annc], %w[props_layer_enabled Props], %w[messages_layer_enabled Msg]].freeze

def look_lines(look, screens, masks)
  PE.kids(look, 'screen_looks').map do |n|
    sl = n.children
    on = LAYERS.select { |f, _| PE.get(sl, f) }.map(&:last)
    theme = PE.get(PE.dig(sl, 'template_document_file_path'), 'absolute_string').to_s
    theme = theme.empty? ? '' : "  theme=#{File.basename(File.dirname(URI.decode_www_form_component(theme)))}"
    m = masks[uuid(sl, 'mask_uuid')]
    "    #{(screens[uuid(sl, 'pro_screen_uuid')] || '?').ljust(26)} #{on.join(' ')}#{theme}#{m ? "  mask=#{m}" : ''}"
  end
end

require 'uri'
if want.nil? || want == 'looks'
  puts "SCREENS: #{screens.values.join(', ')}"
  puts "MASKS: #{masks.values.join(', ')}"
  live = PE.dig(ws, 'live_audience_look')
  puts "LIVE LOOK: #{PE.get(live, 'name')}"
  PE.kids(ws, 'audience_looks').each do |n|
    look = n.children
    puts "LOOK #{PE.get(look, 'name')}"
    puts look_lines(look, screens, masks)
  end
end

exit if want == 'looks'
md = PB.decode(schema, File.binread(File.join(CONF, 'Macros')), 'rv.data.MacrosDocument', PB.new_stats)
TYPES = { 1 => 'stage', 2 => 'media', 3 => 'timer', 4 => 'comm', 5 => 'clear', 6 => 'prop', 7 => 'mask', 8 => 'message',
          13 => 'bkg-media', 14 => 'presentation', 18 => 'look', 23 => 'macro', 24 => 'clear-group', 26 => 'playlist' }.freeze

def describe(act)
  t = PE.get(act, 'type')
  detail = case t
           when 18 then ref_name(PE.dig(act, 'audience_look.identification'))
           when 1
             PE.kids(PE.dig(act, 'stage'), 'stage_screen_assignments').map do |a|
               "#{ref_name(PE.dig(a.children, 'screen'))}=#{ref_name(PE.dig(a.children, 'layout')) || '(none)'}"
             end.join(', ')
           end
  d = PE.get(act, 'delay_time').to_f
  "#{TYPES[t] || "type#{t}"}:#{PE.get(act, 'name')}#{detail && !detail.empty? ? " [#{detail}]" : ''}#{d > 0 ? " +#{d}s" : ''}#{PE.get(act, 'isEnabled') ? '' : ' (off)'}"
end

byid = {}
PE.kids(md, 'macros').each { |n| byid[uuid(n.children, 'uuid')] = n.children }
listed = {}
PE.kids(md, 'macro_collections').each do |cn|
  c = cn.children
  puts "COLLECTION #{PE.get(c, 'name')}"
  PE.kids(c, 'items').each do |it|
    id = uuid(it.children, 'macro_id')
    listed[id] = true
    m = byid[id]
    puts "    #{m ? PE.get(m, 'name') : "missing #{id}"}"
  end
end
puts 'MACROS'
byid.each do |id, m|
  puts "  #{PE.get(m, 'name')}#{listed[id] ? '' : '  (in no collection)'}#{PE.get(m, 'trigger_on_startup') ? '  (startup)' : ''}"
  PE.kids(m, 'actions').each { |a| puts "      #{describe(a.children)}" }
end
