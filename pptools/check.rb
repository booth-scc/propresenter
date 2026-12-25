# Read-only: prove the codec on every ProPresenter file. Prints counts and names only.
require_relative 'pbcodec'

PROTO = ARGV[0] || File.join(__dir__, 'proto')
WS = ARGV[1] || File.expand_path('~/Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter')

if File.file?(File.join(WS, 'DocumentStore', 'workspace-v1.sqlite3'))
  abort "This is a ProPresenter 22 native workspace (DocumentStore/workspace-v1.sqlite3).\n" \
        "pptools reads ProPresenter 7 protobuf workspace files only; its schema/check cannot\n" \
        "read these Loro snapshots. Read-only inventory: ruby inspect_workspace.rb --ws \"#{WS}\"\n" \
        "For ProPresenter 22 decoding/editing use pro-crud: pro-crud workspace inspect \"#{WS}\""
end
abort "no workspace at #{WS}" unless Dir.exist?(WS)

schema = PB::Schema.new(PROTO)
puts "schema: #{schema.msgs.size} messages"

KNOWN = {
  /\.pro\z/ => 'rv.data.Presentation',
  %r{/Playlists/[^/]+\z} => 'rv.data.PlaylistDocument',
  %r{/Themes/.+/Theme\z} => 'rv.data.Template.Document',
  %r{/Configuration/Stage\z} => 'rv.data.Stage.Document',
  %r{/Configuration/Timers\z} => 'rv.data.TimersDocument',
  %r{/Configuration/TestPatterns\z} => 'rv.data.TestPatternDocument',
  %r{/Configuration/Labels\z} => 'rv.data.ProLabelsDocument',
  %r{/Configuration/KeyMappings\z} => 'rv.data.KeyMappingDocument',
  %r{/Configuration/Groups\z} => 'rv.data.ProGroupsDocument',
  %r{/Configuration/ClearGroups\z} => 'rv.data.ClearGroupsDocument',
  %r{/Configuration/Macros\z} => 'rv.data.MacrosDocument',
  %r{/Configuration/Messages\z} => 'rv.data.MessageDocument',
  %r{/Configuration/Props\z} => 'rv.data.PropDocument',
  %r{/Configuration/CCLI\z} => 'rv.data.CCLIDocument',
  %r{/Configuration/Workspace\z} => 'rv.data.ProPresenterWorkspace'
}.freeze

top = schema.msgs.keys.grep(/\Arv\.data\.[^.]+\z/)

def try(schema, buf, type)
  st = PB.new_stats
  msg = PB.decode(schema, buf, type, st)
  [msg, st]
rescue StandardError
  nil
end

results = Hash.new { |h, k| h[k] = [] }
Dir.glob(File.join(WS, '**', '*'), File::FNM_DOTMATCH).sort.each do |path|
  next unless File.file?(path)
  next if path =~ %r{/Media/|/Downloads/|/DocumentStore/|/MediaStore/|/Thumbnails/|\.DS_Store\z}
  rel = path.sub(WS + '/', '')
  buf = File.binread(path)
  next if buf.empty?
  type = KNOWN.find { |re, _| rel =~ re || path =~ re }&.last
  cands = type ? [type] : top
  best = nil
  cands.each do |t|
    r = try(schema, buf, t)
    next unless r
    msg, st = r
    score = [st[:unknown].zero? ? 1 : 0, st[:nodes] - st[:unknown] * 5]
    best = [t, msg, st, score] if best.nil? || (score <=> best[3]) == 1
  end
  if best.nil?
    results[:not_protobuf] << rel
    next
  end
  t, msg, st, = best
  same_lazy = PB.encode(msg) == buf
  same_force = PB.encode(msg, force: true) == buf
  status = if same_force && st[:unknown].zero? then :exact
           elsif same_force then :exact_with_unknown_fields
           elsif same_lazy then :lazy_only
           else :mismatch
           end
  results[status] << "#{rel}  [#{t.sub('rv.data.', '')}#{st[:unknown].positive? ? ", #{st[:unknown]} unknown" : ''}]"
end

results.each do |k, v|
  puts "\n== #{k}: #{v.size}"
  limit = 120
  v.first(limit).each { |l| puts "  #{l}" }
end
puts "\nexact by type:"
results[:exact].map { |l| l[/\[([^\],]+)/, 1] }.each_with_object(Hash.new(0)) { |t, h| h[t] += 1 }.sort_by { |_, c| -c }.each { |t, c| puts "  #{c.to_s.rjust(4)}  #{t}" }
