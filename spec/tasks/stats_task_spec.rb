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

  describe 'v7cms:stats:record' do
    let(:history_path) { File.join(root, 'log', 'stats-history.tsv') }

    def run_record
      Rake::Task['v7cms:stats:record'].reenable
      Rake::Task['v7cms:stats:record'].invoke
    end

    def write_access_log(date, count)
      path = File.join(root, 'access.log')
      line = %(1.2.3.4 - - [#{date.strftime('%d/%b/%Y')}:01:08:29 -0800] "GET / HTTP/2.0" 200 1 "-" "UA"\n)
      File.write(path, line * count)
      ENV['ACCESS_LOG'] = path
    end

    it 'saves yesterday by default and prints the rows and the file path' do
      yesterday = Date.today - 1
      File.write(File.join(root, 'log', "requests-#{yesterday}.log"), "#{yesterday}T10:00:00-08:00\tGET\t/health\t200\n")
      write_access_log(yesterday, 4)

      expect { run_record }.to output(include("#{yesterday}\t1\t4\t25.0\n", history_path)).to_stdout
      expect(File.read(history_path)).to eq("date\treached_ruby\ttotal\tshare_percent\n#{yesterday}\t1\t4\t25.0\n")
    end

    it 'reads DATE and DAYS' do
      ENV['DATE'] = '2026-12-25'
      ENV['DAYS'] = '2'
      File.write(File.join(root, 'log', 'requests-2026-12-24.log'), "x\tGET\t/a\t200\n")
      ENV['ACCESS_LOG'] = root

      expect { run_record }.to output(include("2026-12-24\t1\t\t")).to_stdout
    end

    it 'exits non-zero with a message for a bad DATE, DAYS or ACCESS_LOG' do
      ENV['DATE'] = 'yesterday'
      expect { run_record }.to raise_error(SystemExit).and output(include('DATE must look like')).to_stderr

      ENV['DATE'] = nil
      ENV['DAYS'] = '0'
      expect { run_record }.to raise_error(SystemExit).and output(include('DAYS must be a whole number')).to_stderr

      ENV['DAYS'] = nil
      ENV['ACCESS_LOG'] = File.join(root, 'none.log')
      expect { run_record }.to raise_error(SystemExit).and output(include(File.join(root, 'none.log'))).to_stderr
    end

    it 'exits non-zero with a clear message when the history file cannot be written' do
      FileUtils.mkdir_p(history_path)
      ENV['ACCESS_LOG'] = root

      expect { run_record }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
                           .and output(include('v7cms:stats:record', history_path)).to_stderr
    end
  end
end
