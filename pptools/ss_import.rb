# Unzip Sunday Screens downloads into Documents/ProPresenter Media/Sunday Screens,
# organized as <Collection>/Look N/<Collection> – Look N – A.mp4
#
#   ruby ss_import.rb [--dry-run] [ZIP ...]     (default: ~/Downloads/SS_*.zip)
#
# Zips are left in place. Existing files are never overwritten.
require 'fileutils'
require 'open3'

dry = ARGV.delete('--dry-run')
zips = ARGV.empty? ? Dir[File.expand_path('~/Downloads/SS_*.zip')].sort : ARGV
DEST = File.expand_path('~/Documents/ProPresenter Media/Sunday Screens')
STAGE = File.expand_path('~/Documents/ProPresenter Media/.ss-staging')

FIXES = { 'Ii' => 'II', 'Iii' => 'III', 'And' => 'and', 'Of' => 'of', 'The' => 'the' }.freeze

def collection_label(code)
  words = code.scan(/[A-Z][a-z]*|\d+/)
  words.each_with_index.map { |w, i| i.zero? ? w : (FIXES[w] || w) }.join(' ')
end

total = 0
zips.each do |zip|
  base = File.basename(zip)
  m = base.match(/\ASS_([A-Za-z]+)_look-(\d{3})_HD-H264\.zip\z/) or abort "unexpected zip name: #{base}"
  coll = collection_label(m[1])
  look = m[2].to_i
  members, st = Open3.capture2('unzip', '-Z1', zip)
  abort "cannot read #{base}" unless st.success?
  files = members.lines.map(&:strip).reject { |l| l.end_with?('/') || l.include?('__MACOSX') || l.end_with?('.DS_Store') }
  dir = File.join(DEST, coll, "Look #{look}")
  plan = files.map do |f|
    # File codes don't always match the zip's (e.g. StartsEnds in StartsAndEnds); label comes from the zip.
    fm = File.basename(f).match(/\ASS_[A-Za-z]+_(\d{3})([a-z])_HD\.mp4\z/) or abort "unexpected file #{f} in #{base}"
    abort "look mismatch in #{base}: #{f}" unless fm[1].to_i == look
    [f, File.join(dir, "#{coll} – Look #{look} – #{fm[2].upcase}.mp4")]
  end
  plan.each { |_, t| abort "already exists: #{t}" if File.exist?(t) }
  puts "#{coll} / Look #{look}: #{plan.size} files"
  total += plan.size
  next if dry

  stage = File.join(STAGE, File.basename(zip, '.zip'))
  FileUtils.rm_rf(stage)
  FileUtils.mkdir_p(stage)
  _, err, st = Open3.capture3('unzip', '-q', '-j', zip, '-x', '__MACOSX/*', '*.DS_Store', '-d', stage)
  abort "unzip failed for #{base}: #{err}" unless st.success?
  FileUtils.mkdir_p(dir)
  plan.each do |src, target|
    from = File.join(stage, File.basename(src))
    abort "missing after unzip: #{src}" unless File.file?(from)
    File.rename(from, target)
  end
  FileUtils.rm_rf(stage)
end
FileUtils.rm_rf(STAGE) unless dry
puts "#{dry ? 'DRY RUN: ' : ''}#{total} files from #{zips.size} zips -> #{DEST}"
