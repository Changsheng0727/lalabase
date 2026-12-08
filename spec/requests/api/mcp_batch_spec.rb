# frozen_string_literal: true

require 'rails_helper'

# What: one POST to /api/mcp runs at most one call. A body whose JSON value is
#   an array is answered with the batch refusal and runs nothing, whatever the
#   text holds around that array. A body that cannot be parsed gets the SDK's
#   parse error. Every other body gets the answer it got before, byte for byte.
# Type: request spec through /api/mcp, Mcp::Dispatcher and the mcp gem.
# Why: the dispatcher decides "is this a batch" on the value the SDK will run,
#   parsed with the SDK's own parse call, so the check and the SDK answer the
#   same question. The per-token throttle counts the POST, not the calls in it.
#
# The expectations for a lead-in follow the parser: where the json gem reads
# the text as an array, the answer is the batch refusal; where it cannot read
# the text, the parse error. Neither runs a call. A json release that reads
# fewer lead-ins keeps this spec green.
#
# Security spec: tagged :ci_guard and listed in .github/workflows/guards.yml.
RSpec.describe 'MCP: one POST runs at most one call', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:role) { create(:role, organisation: organisation) }

  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
  end

  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  let!(:project_permission) do
    ActsAsTenant.with_tenant(organisation) do
      create(:project_permission, user: user, project: project, tickets_access: :read_write)
    end
  end

  def build_pat(read_only:)
    token = build(:personal_access_token, user: user, organisations: [organisation], read_only: read_only)
    token.token_hash = nil
    token.token_prefix = nil
    token.generate_token!
    token
  end

  let(:write_pat) { build_pat(read_only: false) }
  let(:read_pat) { build_pat(read_only: true) }

  # A body of bytes that are no UTF-8 goes as text/plain: Rails' JSON parameter
  # parser reads an application/json body before the controller and refuses
  # such bytes itself. The controller reads the raw body either way.
  def post_mcp(body, token: write_pat, content_type: 'application/json')
    post '/api/mcp', params: body,
                     headers: { 'Authorization' => "Bearer #{token.token}", 'CONTENT_TYPE' => content_type }
  end

  def call(id, name, arguments)
    { jsonrpc: '2.0', id: id, method: 'tools/call', params: { name: name, arguments: arguments } }
  end

  let(:ticket_batch) do
    (1..3).map { |id| call(id, 'create_ticket', { project_id: project.id, title: "Stapel #{id}" }) }.to_json
  end

  let(:batch_refusal) do
    '{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Invalid Request",' \
      '"data":"Batch requests are not supported"}}'
  end

  let(:parse_error) { '{"jsonrpc":"2.0","error":{"code":-32700,"message":"Parse error","data":"Invalid JSON"}}' }

  # The answer for a text, by the value the SDK's parse call reads from it.
  def expected_refusal(text)
    JSON.parse(text, symbolize_names: true).is_a?(Array) ? batch_refusal : parse_error
  rescue JSON::ParserError, EncodingError
    parse_error
  end

  def tickets
    ActsAsTenant.without_tenant { Ticket.count }
  end

  describe 'a batch of writes' do
    it 'is refused and creates nothing' do
      expect(Mcp::ToolCall).not_to receive(:new)
      expect { post_mcp(ticket_batch) }.not_to(change { tickets })

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(batch_refusal)
    end

    it 'is refused as an empty array' do
      post_mcp('[]')
      expect(response.body).to eq(batch_refusal)
    end

    # Texts in front of the array. Whether the json gem reads one of them is
    # the parser's business; the expectation follows it (expected_refusal).
    {
      'a block comment' => '/**/',
      'a block comment with text' => '/* client */',
      'a block comment of stars' => '/***/',
      'a line comment and LF' => "// client\n",
      'a line comment and CRLF' => "// client\r\n",
      'whitespace, then a comment' => " \t\r\n/**/",
      'two comments in a row' => "/* a */// b\n",
      'a line comment, then a block comment' => "// a\n/* b */",
      'a line comment and CR only' => "// client\r",
      'a line comment without a line break' => '// client',
      'a form feed' => "\f",
      'a vertical tab' => "\v",
      'a byte order mark' => "\uFEFF",
      'a no-break space' => "\u00A0",
      'a NUL byte' => "\u0000",
      'a hash comment' => "# client\n"
    }.each do |label, lead|
      it "runs nothing behind #{label}" do
        text = "#{lead}#{ticket_batch}"

        expect(Mcp::ToolCall).not_to receive(:new)
        expect { post_mcp(text) }.not_to(change { tickets })

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq(expected_refusal(text))
      end
    end

    it 'runs nothing with a comment on both sides of the array' do
      text = "/**/#{ticket_batch}// end\n"

      expect { post_mcp(text) }.not_to(change { tickets })
      expect(response.body).to eq(expected_refusal(text))
    end

    it 'runs nothing for an empty array behind a comment' do
      post_mcp("/**/[]\n")
      expect(response.body).to eq(expected_refusal("/**/[]\n"))
    end
  end

  describe 'a batch of reads with a read-only token' do
    it 'is refused the same way' do
      reads = [call(1, 'list_organisations', {}), call(2, 'list_projects', { organisation_id: organisation.id })]

      expect(Mcp::ToolCall).not_to receive(:new)
      post_mcp(reads.to_json, token: read_pat)
      expect(response.body).to eq(batch_refusal)

      post_mcp("/**/#{reads.to_json}", token: read_pat)
      expect(response.body).to eq(expected_refusal("/**/#{reads.to_json}"))
    end
  end

  describe 'a text that cannot be parsed' do
    it 'answers no body at all with the parse error' do
      expect(Mcp::Dispatcher.new(token: read_pat).handle_json(nil)).to eq(parse_error)
    end

    {
      'an empty body' => '',
      'text that is no JSON' => 'not json',
      'a truncated object' => '{"jsonrpc":"2.0","id":1,',
      'a key of bytes that are no UTF-8' => "{\"\xFF\":1}".b
    }.each do |label, text|
      it "gets the SDK's parse error for #{label}" do
        expect(MCP::Server).not_to receive(:new)
        post_mcp(text, content_type: 'text/plain')

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq(parse_error)
      end

      # The dispatcher answers this itself; the SDK would answer the same text
      # with these bytes. Red here means the SDK changed its answer.
      it "answers #{label} as MCP::Server#handle_json does" do
        sdk_answer = MCP::Server.new(name: Mcp::Dispatcher::SERVER_NAME).handle_json(text)
        expect(Mcp::Dispatcher.new(token: read_pat).handle_json(text)).to eq(sdk_answer)
      end
    end
  end

  describe 'a body that is no batch' do
    {
      'a scalar' => ['42', 200,
                     '{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request",' \
                     '"data":"Request must be an array or a hash"}}'],
      'null' => ['null', 200,
                 '{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request",' \
                 '"data":"Request must be an array or a hash"}}'],
      'an object without a method' => ['{"jsonrpc":"2.0","id":1}', 200,
                                       '{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"Invalid Request",' \
                                       '"data":"Method name must be a string and not start with \"rpc.\""}}'],
      'a notification' => ['{"jsonrpc":"2.0","method":"notifications/initialized"}', 202, ''],
      'a ping' => ['{"jsonrpc":"2.0","id":7,"method":"ping"}', 200, '{"jsonrpc":"2.0","id":7,"result":{}}']
    }.each do |label, (body, status, answer)|
      it "keeps its answer for #{label}" do
        post_mcp(body)

        expect(response).to have_http_status(status)
        expect(response.body).to eq(answer)
      end
    end

    # A tool name of bytes that are no UTF-8 is refused like every name that
    # names no tool: the SDK repeats it with those bytes replaced by U+FFFD.
    # Until mcp 1.13 it could not generate the answer that repeated the bytes
    # and answered an internal error (-32603) in its place.
    it 'keeps the refusal of an unknown tool for a tool name of bytes that are no UTF-8' do
      body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"\xFF\",\"arguments\":{}}}".b
      post_mcp(body, content_type: 'text/plain')

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq('{"jsonrpc":"2.0","id":1,"error":{"code":-32602,"message":"Invalid params",' \
                                  "\"data\":\"Tool not found: \uFFFD\"}}")
    end

    it 'keeps the answer of one tools/list' do
      body = '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
      post_mcp(body, token: read_pat)

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(Mcp::Dispatcher.new(token: read_pat).send(:build_server).handle_json(body))
    end

    it 'runs one tools/call' do
      expect { post_mcp(call(1, 'create_ticket', { project_id: project.id, title: 'Einzeln' }).to_json) }
        .to change { tickets }.by(1)

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig('result', 'isError')).not_to be(true)
    end
  end
end
