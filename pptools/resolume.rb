# Command-line bridge to Resolume Arena through Resolume's bundled MCP server.
#
#   ruby resolume.rb                      list tools
#   ruby resolume.rb TOOL ACTION [JSON]   call a tool, e.g.
#   ruby resolume.rb status get
#   ruby resolume.rb composition get
#   ruby resolume.rb column trigger '{"index":2}'
#   ruby resolume.rb --raw TOOL '{"action":"get"}'   full arguments as JSON
#   ruby resolume.rb --script FILE        one "TOOL {json}" call per line, one connection;
#                                         stops at the first error
#
# Arena must be running. No webserver or OSC setup is needed.
require 'json'
require 'open3'
require 'base64'

BIN = '/Applications/Resolume Arena/mcp/resolume_arena_mcp_server'.freeze
abort "Resolume MCP server not found at #{BIN}" unless File.executable?(BIN)

calls =
  if (i = ARGV.index('--script'))
    File.readlines(ARGV[i + 1], encoding: 'UTF-8').map(&:strip).reject { |l| l.empty? || l.start_with?('#') }
        .map { |l| t, j = l.split(' ', 2); [t, JSON.parse(j || '{}')] }
  elsif ARGV.delete('--raw')
    [[ARGV.shift, JSON.parse(ARGV.shift || '{}')]]
  elsif (tool = ARGV.shift)
    [[tool, { 'action' => ARGV.shift || 'get' }.merge(JSON.parse(ARGV.shift || '{}'))]]
  else
    []
  end

Open3.popen3([BIN, BIN]) do |stdin, stdout, _stderr, thr|
  id = 0
  call = lambda do |method, params = nil|
    stdin.puts({ jsonrpc: '2.0', id: id += 1, method: method, params: params }.compact.to_json)
    stdin.flush
    loop do
      line = stdout.gets or abort('Resolume MCP server closed the connection')
      msg = JSON.parse(line) rescue next
      return msg if msg['id'] == id
    end
  end

  call.('initialize', protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'pptools', version: '1' })
  stdin.puts({ jsonrpc: '2.0', method: 'notifications/initialized' }.to_json)

  if calls.empty?
    call.('tools/list').dig('result', 'tools').each do |t|
      puts "#{t['name'].ljust(12)} #{t['description'].to_s.lines.first.to_s.strip[0, 100]}"
    end
  else
    # The server gates every tool on reading its instructions; they arrived with initialize.
    call.('tools/call', name: 'status', arguments: { action: 'instructions', injected: true })
    calls.each do |tool, args|
      res = call.('tools/call', name: tool, arguments: args)
      abort JSON.pretty_generate(res['error']) if res['error']
      (res.dig('result', 'content') || []).each do |c|
        case c['type']
        when 'text' then puts c['text']
        when 'image'
          path = File.join(Dir.pwd, "resolume-#{Time.now.strftime('%H%M%S')}.#{c['mimeType'].to_s.split('/').last}")
          File.binwrite(path, Base64.decode64(c['data']))
          puts "[image saved: #{path}]"
        end
      end
      next unless res.dig('result', 'isError')
      warn "failed: #{tool} #{args.to_json}" if calls.size > 1
      exit 1
    end
  end
  stdin.close
  thr.join(2) || Process.kill('TERM', thr.pid)
end
