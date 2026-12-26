# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe V7CMS::RequestHistory do
  let(:root) { Dir.mktmpdir('v7cms-history') }
  let(:home) { Dir.mktmpdir('v7cms-history-home') }
  let(:day) { Date.new(2026, 12, 25) }
  let(:history_path) { File.join(root, 'log', 'stats-history.tsv') }
  let(:header) { "date\treached_ruby\ttotal\tshare_percent" }

  after do
    FileUtils.rm_rf(root)
    FileUtils.rm_rf(home)
  end

  def write_requests(date, count)
    FileUtils.mkdir_p(File.join(root, 'log'))
    body = Array.new(count) { "#{date}T10:00:00-08:00\tGET\t/health\t200\n" }.join
    File.write(File.join(root, 'log', "requests-#{date}.log"), body)
  end

  def access_log(counts)
    path = File.join(root, 'access.log')
    lines = counts.flat_map do |date, count|
      Array.new(count) { %(1.2.3.4 - - [#{date.strftime('%d/%b/%Y')}:01:08:29 -0800] "GET / HTTP/2.0" 200 1 "-" "UA"\n) }
    end
    File.write(path, lines.join)
    path
  end

  def history(days: 1, access_log: nil, date: day)
    stats = V7CMS::RequestStats.new(date: date, days: days, access_log: access_log, project_root: root, home: home)
    described_class.new(stats: stats, project_root: root)
  end

  def file_lines
    File.read(history_path).split("\n")
  end

  describe '#record' do
    it 'writes a header and one tab-separated row with the share to one decimal' do
      write_requests(day, 5)

      history(access_log: access_log(day => 100)).record

      expect(file_lines).to eq([header, "2026-12-25\t5\t100\t5.0"])
    end

    it 'returns the rows for the requested days, without the header' do
      write_requests(day, 5)

      rows = history(access_log: access_log(day => 100)).record

      expect(rows).to eq(["2026-12-25\t5\t100\t5.0"])
    end

    it 'sorts rows by date ascending' do
      write_requests(day, 1)
      write_requests(day - 1, 2)
      log = access_log(day => 10, (day - 1) => 10)

      history(days: 2, access_log: log).record

      expect(file_lines.drop(1).map { |l| l.split("\t").first }).to eq(%w[2026-12-24 2026-12-25])
    end

    it 'leaves total and share empty when the total is unknown, but records the Ruby count' do
      write_requests(day, 7)

      history.record

      expect(file_lines).to eq([header, "2026-12-25\t7\t\t"])
    end

    it 'leaves total and share empty when the access log looks incomplete for the day' do
      write_requests(day, 9)

      history(access_log: access_log(day => 3)).record

      expect(file_lines.last).to eq("2026-12-25\t9\t\t")
    end

    it 'records a day with no request log not at all' do
      write_requests(day, 1)

      history(days: 2, access_log: access_log(day => 10, (day - 1) => 10)).record

      expect(file_lines.drop(1).map { |l| l.split("\t").first }).to eq(['2026-12-25'])
    end

    it 'writes a header-only file when no requested day has a request log' do
      history.record

      expect(file_lines).to eq([header])
    end

    it 'replaces the row for a date it already holds and keeps other rows exactly' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n2026-12-20\t3\t30\t10.0\n2026-12-25\t7\t\t\n")
      write_requests(day, 7)

      history(access_log: access_log(day => 70)).record

      expect(file_lines).to eq([header, "2026-12-20\t3\t30\t10.0", "2026-12-25\t7\t70\t10.0"])
    end

    it 'never replaces a row that has a total with one that has none' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n2026-12-25\t7\t70\t10.0\n")
      write_requests(day, 8)

      rows = history.record

      expect(file_lines).to eq([header, "2026-12-25\t7\t70\t10.0"])
      expect(rows).to eq(["2026-12-25\t7\t70\t10.0"])
    end

    it 'prints a kept row for a requested day whose request log has been deleted' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n2026-12-25\t7\t70\t10.0\n")

      expect(history.record).to eq(["2026-12-25\t7\t70\t10.0"])
    end

    it 'replaces a row that has no total with a fresh one that has no total' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n2026-12-25\t7\t\t\n")
      write_requests(day, 9)

      history.record

      expect(file_lines.last).to eq("2026-12-25\t9\t\t")
    end

    it 'is idempotent' do
      write_requests(day, 5)
      log = access_log(day => 100)

      history(access_log: log).record
      first = File.read(history_path)
      history(access_log: log).record

      expect(File.read(history_path)).to eq(first)
    end

    it 'keeps lines it cannot parse, after the header' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n# note from me\n2026-12-20\t3\t30\t10.0\nnot a row\n")
      write_requests(day, 1)

      history.record

      expect(file_lines).to eq([header, '# note from me', 'not a row', "2026-12-20\t3\t30\t10.0", "2026-12-25\t1\t\t"])
    end

    it 'creates log/ when it is missing' do
      expect(File).not_to exist(File.join(root, 'log'))

      history.record

      expect(File).to exist(history_path)
    end

    it 'writes through a temporary file in log/ and leaves none behind' do
      write_requests(day, 1)
      expect(File).to receive(:rename).with(satisfy { |from| File.dirname(from) == File.join(root, 'log') }, history_path).and_call_original

      history.record

      expect(Dir.children(File.join(root, 'log')).sort).to eq(%w[requests-2026-12-25.log stats-history.lock stats-history.tsv])
    end

    it 'holds an exclusive lock from reading the old file to writing the new one' do
      write_requests(day, 1)
      lock_path = File.join(root, 'log', 'stats-history.lock')
      held = { read: nil, write: nil }
      probe = lambda do
        File.open(lock_path, File::RDWR | File::CREAT) { |f| f.flock(File::LOCK_EX | File::LOCK_NB) == false }
      end
      recorder = history
      allow(recorder).to receive(:read_existing).and_wrap_original do |original|
        held[:read] = probe.call
        original.call
      end
      allow(File).to receive(:rename).and_wrap_original do |original, *args|
        held[:write] = probe.call
        original.call(*args)
      end

      recorder.record

      expect(held).to eq(read: true, write: true)
      expect(probe.call).to be(false)
    end

    it 'keeps the old file whole and removes its temporary file when the rename fails' do
      FileUtils.mkdir_p(File.dirname(history_path))
      File.write(history_path, "#{header}\n2026-12-20\t3\t30\t10.0\n")
      write_requests(day, 1)
      allow(File).to receive(:rename).and_raise(Errno::EACCES)

      expect { history.record }.to raise_error(described_class::Error, include('stats-history.tsv'))
      expect(File.read(history_path)).to eq("#{header}\n2026-12-20\t3\t30\t10.0\n")
      expect(Dir.children(File.join(root, 'log'))).to contain_exactly('requests-2026-12-25.log', 'stats-history.lock', 'stats-history.tsv')
    end

    it 'raises an error with a clear message when the file cannot be written' do
      FileUtils.mkdir_p(history_path)

      expect { history.record }.to raise_error(described_class::Error, include(history_path))
    end
  end

  describe '#path' do
    it 'is log/stats-history.tsv under the project root' do
      expect(history.path).to eq(history_path)
    end
  end
end
