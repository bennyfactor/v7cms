# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'tmpdir'

RSpec.describe 'v7cms:stats' do # rubocop:disable RSpec/DescribeClass
  let(:root) { Dir.mktmpdir('v7cms_stats_task') }

  around do |example|
    original = Rake.application
    saved = ENV.to_h.slice('DATE', 'DAYS', 'ACCESS_LOG')
    example.run
  ensure
    %w[DATE DAYS ACCESS_LOG].each { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
    Rake.application = original
    FileUtils.rm_rf(root)
  end

  before do
    Rake.application = Rake::Application.new
    load File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake')
    allow(V7CMS).to receive(:project_root).and_return(root)
    FileUtils.mkdir_p(File.join(root, 'log'))
  end

  def run_task
    Rake::Task['v7cms:stats'].reenable
    Rake::Task['v7cms:stats'].invoke
  end

  it 'defaults to yesterday and prints the report' do
    yesterday = Date.today - 1
    File.write(File.join(root, 'log', "requests-#{yesterday}.log"), "#{yesterday}T10:00:00-08:00\tGET\t/health\t200\n")
    ENV['ACCESS_LOG'] = root

    expect { run_task }.to output(%r{#{yesterday}  reached Ruby 1 requests.*GET /health}m).to_stdout
  end

  it 'reads DATE, DAYS and ACCESS_LOG from the environment' do
    ENV['DATE'] = '2026-12-25'
    ENV['DAYS'] = '2'
    ENV['ACCESS_LOG'] = root

    expect { run_task }.to output(/2026-12-24  no request log.*2026-12-25  no request log/m).to_stdout
  end

  it 'exits non-zero with a message for a bad DATE' do
    ENV['DATE'] = 'yesterday'

    expect { run_task }.to raise_error(SystemExit).and output(/DATE must look like/).to_stderr
  end

  it 'exits non-zero naming the path when ACCESS_LOG is neither a file nor a directory' do
    ENV['ACCESS_LOG'] = File.join(root, 'none.log')

    expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
                       .and output(include(File.join(root, 'none.log'))).to_stderr
  end

  it 'exits non-zero with a message for a bad DAYS' do
    ENV['DAYS'] = '500'

    expect { run_task }.to raise_error(SystemExit).and output(include('DAYS must be a whole number from 1 to 366')).to_stderr
  end
end
