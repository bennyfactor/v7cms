# frozen_string_literal: true

require 'spec_helper'
require 'rake'

RSpec.describe 'v7cms:build' do # rubocop:disable RSpec/DescribeClass
  around do |example|
    original = Rake.application
    example.run
  ensure
    Rake.application = original
  end

  before do
    Rake.application = Rake::Application.new
    load File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake')
  end

  it 'runs a full build' do
    expect(V7CMS::StaticSite).to receive(:build_all).once
                                                    .and_return(built: ['/posts/a'], removed: [], failed: [])

    expect { Rake::Task['v7cms:build'].invoke }.to output(a_string_including('1 built')).to_stdout
  end

  it 'is also available as v7cms:regenerate' do
    expect(V7CMS::StaticSite).to receive(:build_all).once.and_return(built: [], removed: [], failed: [])

    expect { Rake::Task['v7cms:regenerate'].invoke }.to output(a_string_including('0 built')).to_stdout
  end

  it 'exits non-zero when a path fails' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_return(built: [], removed: [], failed: ['/posts/a'])

    expect { Rake::Task['v7cms:build'].invoke }.to raise_error(SystemExit).and output(a_string_including('FAILED: /posts/a')).to_stdout
  end
end
