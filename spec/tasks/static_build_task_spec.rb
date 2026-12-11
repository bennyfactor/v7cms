# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'tmpdir'

RSpec.describe 'v7cms:build and v7cms:regenerate' do # rubocop:disable RSpec/DescribeClass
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

  let(:failing) { { built: [], removed: [], failed: ['/posts/a'] } }

  it 'v7cms:build runs a full build' do
    expect(V7CMS::StaticSite).to receive(:build_all).once
                                                    .and_return(built: ['/posts/a'], removed: [], failed: [])

    expect { Rake::Task['v7cms:build'].invoke }.to output(a_string_including('1 built')).to_stdout
  end

  it 'v7cms:build exits non-zero when a path fails' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_return(failing)

    expect { Rake::Task['v7cms:build'].invoke }.to raise_error(SystemExit).and output(a_string_including('FAILED: /posts/a')).to_stdout
  end

  it 'v7cms:regenerate runs the same build and prints the same counts' do
    expect(V7CMS::StaticSite).to receive(:build_all).once.and_return(built: [], removed: [], failed: [])

    expect { Rake::Task['v7cms:regenerate'].invoke }.to output(a_string_including('0 built')).to_stdout
  end

  it 'v7cms:regenerate lists failures with a warning but does not exit' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_return(failing)

    expect { Rake::Task['v7cms:regenerate'].invoke }
      .to output(a_string_including('FAILED: /posts/a').and(a_string_including('WARNING'))).to_stdout
  end

  it 'v7cms:regenerate prints no warning when everything built' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_return(built: ['/posts/a'], removed: [], failed: [])

    expect { Rake::Task['v7cms:regenerate'].invoke }.not_to output(a_string_including('WARNING')).to_stdout
  end

  it 'v7cms:regenerate warns and exits normally when the build itself raises' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_raise(ActiveRecord::ConnectionNotEstablished, 'no database')

    expect { Rake::Task['v7cms:regenerate'].invoke }
      .to output(a_string_including('WARNING').and(a_string_including('ActiveRecord::ConnectionNotEstablished: no database'))
        .and(a_string_including('rake v7cms:build'))).to_stdout
  end

  it 'v7cms:build lets an error raised by the build propagate' do
    allow(V7CMS::StaticSite).to receive(:build_all).and_raise(ActiveRecord::ConnectionNotEstablished, 'no database')

    expect { Rake::Task['v7cms:build'].invoke }.to raise_error(ActiveRecord::ConnectionNotEstablished).and output.to_stdout
  end

  context 'with a .env file in the working directory' do
    around do |example|
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, '.env'), "RECAPTCHA_SITE_KEY=abc\n")
        saved_env = ENV.to_h
        ENV['RACK_ENV'] = 'production'
        ENV.delete('RECAPTCHA_SITE_KEY')
        Dir.chdir(dir) { example.run }
      ensure
        ENV.replace(saved_env)
      end
    end

    it 'loads it before building, even when RACK_ENV is production' do
      allow(V7CMS::StaticSite).to receive(:build_all).and_return(built: [], removed: [], failed: [])

      Rake::Task['v7cms:build'].invoke

      expect(ENV.fetch('RECAPTCHA_SITE_KEY', nil)).to eq('abc')
    end

    it 'does not override a variable that is already set' do
      ENV['RECAPTCHA_SITE_KEY'] = 'from-shell'
      allow(V7CMS::StaticSite).to receive(:build_all).and_return(built: [], removed: [], failed: [])

      Rake::Task['v7cms:regenerate'].invoke

      expect(ENV.fetch('RECAPTCHA_SITE_KEY', nil)).to eq('from-shell')
    end
  end
end
