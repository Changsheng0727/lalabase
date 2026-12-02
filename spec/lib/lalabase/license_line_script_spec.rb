# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'securerandom'
require 'tmpdir'

# What: script/license_line, in a throwaway repository.
# Why:  Anybody may open a pull request. A contribution comes in under the
#       Apache License 2.0 as well only when its commits say so; without the
#       line it would be AGPL only, and the maintainer no longer the only
#       holder of the rights. The check holds the merge, nobody has to remember.
RSpec.describe 'script/license_line', :ci_guard do
  let(:script) { File.expand_path('../../../script/license_line', __dir__) }
  let(:maintainer) { '927474+gboyke@users.noreply.github.com' }
  let(:stranger) { '1+someone@users.noreply.github.com' }

  around do |example|
    Dir.mktmpdir('license-line-') do |tmp|
      @work = tmp
      example.run
    end
  end

  def git(*args, email: maintainer)
    env = { 'GIT_AUTHOR_EMAIL' => email, 'GIT_COMMITTER_EMAIL' => email }
    out, status = Open3.capture2e(env, 'git', '-C', @work, '-c', 'user.name=t', *args)
    raise "git #{args.join(' ')}: #{out}" unless status.success?

    out.strip
  end

  def commit(message, email: maintainer)
    File.write(File.join(@work, "#{SecureRandom.hex(4)}.txt"), "x\n")
    git('add', '-A')
    git('commit', '-q', '-m', message, email: email)
    git('rev-parse', 'HEAD')
  end

  def check(range = "#{@base}..HEAD")
    out, status = Open3.capture2e('ruby', script, range, chdir: @work)
    [out, status.success?]
  end

  before do
    git('init', '-q', '-b', 'main')
    @base = commit('init')
  end

  it 'passes a commit of a contributor that ends with the line' do
    commit("feat: a thing\n\nWhy it helps.\n\nLicense: Apache-2.0", email: stranger)
    commit("fix: more\n\nLicense: Apache-2.0\nSigned-off-by: Someone <#{stranger}>", email: stranger)

    out, ok = check

    expect(ok).to be(true), out
    expect(out).to include('2 commits')
  end

  it 'refuses a commit of a contributor without the line, and names it' do
    commit("feat: fine\n\nLicense: Apache-2.0", email: stranger)
    sha = commit('feat: no line', email: stranger)

    out, ok = check

    expect(ok).to be(false)
    expect(out).to include('1 commits do not end', "#{sha[0, 10]} feat: no line")
  end

  it 'takes only the line at the end of the message, with this license' do
    commit("feat: x\n\nLicense: Apache-2.0\n\nmore text after it", email: stranger)
    commit("feat: y\n\nLicense: MIT", email: stranger)

    out, ok = check

    expect(ok).to be(false)
    expect(out).to include('2 commits do not end')
  end

  it 'asks nothing of the maintainer and of Dependabot' do
    commit('feat: mine')
    commit('chore(deps): bump', email: '49699333+dependabot[bot]@users.noreply.github.com')

    expect(check.last).to be(true)
  end

  it 'asks nothing of a merge, but of the commits it brings' do
    git('checkout', '-q', '-b', 'side')
    commit('feat: side without line', email: stranger)
    git('checkout', '-q', 'main')
    commit('feat: main')
    git('merge', '-q', '--no-ff', '-m', 'Merge branch side', 'side', email: stranger)

    out, ok = check

    expect(ok).to be(false)
    expect(out).to include('1 commits do not end', 'feat: side without line')
  end

  it 'stops on a range git cannot read' do
    out, ok = check('deadbeef..HEAD')

    expect(ok).to be(false)
    expect(out).to include('Nothing was checked')
  end
end
