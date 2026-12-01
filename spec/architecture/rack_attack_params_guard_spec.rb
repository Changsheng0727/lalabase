# frozen_string_literal: true

require 'rails_helper'
require 'ripper'

# Guard: the throttles read a request's parameters through Rack::Attack.rails_params.
#
# Rack merges query and body the other way round from Rails, parses no JSON
# body and raises on a parameter of an unexpected shape. A throttle that keys
# a bucket on a parameter read through Rack's view can count another value than
# the one the controller acts on. rails_params is Rails' own parse, the one the
# controller reads, and it answers an unreadable request with no parameters.
#
# A tripwire, not a proof: it reads config/initializers/rack_attack.rb only,
# leaves comments out, and does not see a request object under another name.
RSpec.describe 'Rack::Attack reads parameters through rails_params' do
  let(:initializer) { Rails.root.join('config/initializers/rack_attack.rb') }
  let(:rack_view) { /\b(?:req|request)\s*\.\s*(?:params|GET|POST)\b/ }
  let(:comment_tokens) { %i[on_comment on_embdoc_beg on_embdoc on_embdoc_end] }

  def code_lines(source)
    Ripper.lex(source).reject { |(_, type, _)| comment_tokens.include?(type) }
          .group_by { |((line, _), _, _)| line }
          .transform_values { |tokens| tokens.map { |(_, _, text)| text }.join }
  end

  it 'finds no reader of Rack’s parameters in the initializer' do
    offenders = code_lines(initializer.read).select { |_, text| text.match?(rack_view) }
                                            .map { |line, text| "rack_attack.rb:#{line}: #{text.strip}" }

    expect(offenders).to be_empty, <<~MESSAGE
      config/initializers/rack_attack.rb reads a request's parameters through
      Rack (req.params, req.GET or req.POST). Read them through
      Rack::Attack.rails_params(req) instead: Rails' own parse, the one the
      controller reads, and no parameters for a request Rails cannot read.

      #{offenders.join("\n")}
    MESSAGE
  end

  it 'has the helper to point to' do
    expect(Rack::Attack).to respond_to(:rails_params)
  end

  it 'sees each form in code and none in a comment' do
    source = <<~RUBY
      a = req.params['x']
      b = req.GET['x']
      c = request.POST['x']
      # req.params in a comment
      d = rails_params(req)['x']
    RUBY

    expect(code_lines(source).select { |_, text| text.match?(rack_view) }.keys).to eq([1, 2, 3])
  end
end
