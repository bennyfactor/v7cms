# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'zlib'

RSpec.describe V7CMS::RequestStats do
  let(:root) { Dir.mktmpdir('v7cms-stats') }
  let(:home) { Dir.mktmpdir('v7cms-stats-home') }
  let(:day) { Date.new(2026, 12, 25) }

  after do
    FileUtils.rm_rf(root)
    FileUtils.rm_rf(home)
  end

  def write_requests(date, entries)
    FileUtils.mkdir_p(File.join(root, 'log'))
    body = entries.map { |method, path, status| "#{date}T10:00:00-08:00\t#{method}\t#{path}\t#{status}\n" }.join
    File.write(File.join(root, 'log', "requests-#{date}.log"), body)
  end

  def access_line(date, hour: 1, path: '/')
    stamp = date.strftime('%d/%b/%Y')
    %(1.2.3.4 - - [#{stamp}:0#{hour}:08:29 -0800] "GET #{path} HTTP/2.0" 200 1203 "-" "UA"\n)
  end

  def stats(**)
    described_class.new(date: day, project_root: root, home: home, **)
  end

  describe '#days' do
    it 'gives each day as data: date, Ruby count (nil without a request log) and total (nil when unknown)' do
      write_requests(day, [%w[GET /a 200], %w[GET /b 200]])
      log = File.join(root, 'access.log')
      File.write(log, access_line(day) * 4)

      result = described_class.new(date: day, days: 2, access_log: log, project_root: root, home: home).days

      expect(result.map(&:to_a)).to eq([[day - 1, nil, 0], [day, 2, 4]])
    end

    it 'counts once, so the report afterwards shows the same paths' do
      write_requests(day, [%w[GET /a 200]])
      instance = stats

      instance.days
      instance.days

      expect(instance.report).to include('   1  GET /a')
    end
  end

  describe 'an access log that cannot be read' do
    it 'gives no share for a day when one of its files is corrupt, and names the file' do
      write_requests(day, [['GET', '/', 200]])
      dir = File.join(root, 'logs')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 4)
      File.write(File.join(dir, "access.log.#{day - 1}.gz"), 'this is not gzip data')

      report = stats(access_log: dir).report

      expect(report).to start_with(
        "2026-12-25  reached Ruby 1 requests (total unknown: could not read access.log.2026-12-24.gz)\n"
      )
      expect(report).not_to include('%')
    end

    it "is not affected by the following day's file, which cannot hold this day's requests" do
      write_requests(day, [['GET', '/', 200]])
      dir = File.join(root, 'logs')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 4)
      File.write(File.join(dir, "access.log.#{day + 1}.gz"), 'this is not gzip data')

      expect(stats(access_log: dir).report).to start_with("2026-12-25  reached Ruby 1 of 4 requests (25.0%)\n")
    end

    it 'leaves that day out of the total' do
      write_requests(day, [['GET', '/', 200]])
      write_requests(day - 3, [['GET', '/', 200]])
      dir = File.join(root, 'logs')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 4)
      File.write(File.join(dir, "access.log.#{day - 1}.gz"), 'this is not gzip data')
      File.write(File.join(dir, "access.log.#{day - 3}"), access_line(day - 3) * 10)

      report = stats(access_log: dir, days: 4).report

      expect(report).to include('2026-12-22  reached Ruby 1 of 10 requests (10.0%)')
      expect(report).to include('Total      reached Ruby 1 of 10 requests (10.0%)')
    end
  end

  describe 'one day with a plain access log' do
    it 'prints the Ruby count, the total and the share with one decimal' do
      write_requests(day, Array.new(20) { ['GET', '/api/auth/me', 200] })
      access = File.join(root, 'access.log')
      File.write(access, (access_line(day) * 400) + (access_line(day - 1) * 7))

      expect(stats(access_log: access).report).to start_with("2026-12-25  reached Ruby 20 of 400 requests (5.0%)\n")
    end

    it 'counts only lines whose own timestamp is on that date, whatever the file name says' do
      write_requests(day, [['GET', '/', 200]])
      dir = File.join(root, 'logs')
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "access.log.#{day}"), (access_line(day) * 3) + (access_line(day + 1) * 5) + (access_line(day - 1) * 9))

      expect(stats(access_log: dir).report).to include('reached Ruby 1 of 3 requests (33.3%)')
    end
  end

  describe 'finding the access log' do
    let(:dir) { File.join(root, 'logs') }

    before do
      FileUtils.mkdir_p(dir)
      write_requests(day, [['GET', '/', 200]])
    end

    it 'prefers the plain dated file to its gzipped copy, and adds the undated access.log' do
      File.write(File.join(dir, 'access.log'), access_line(day) * 9)
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day}.gz")) { |gz| gz.write(access_line(day) * 4) }

      expect(stats(access_log: dir).report).to include('of 13 requests')

      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 2)

      expect(stats(access_log: dir).report).to include('of 11 requests')
    end

    it 'reads a gzipped access log' do
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day}.gz")) { |gz| gz.write(access_line(day) * 5) }

      expect(stats(access_log: dir).report).to include('reached Ruby 1 of 5 requests (20.0%)')
    end

    it 'filters the undated access.log by date' do
      File.write(File.join(dir, 'access.log'), (access_line(day) * 2) + (access_line(day + 1) * 6))

      expect(stats(access_log: dir).report).to include('of 2 requests')
    end

    it 'sums a day that is split across the previous day\'s file, its own file and the undated file' do
      File.write(File.join(dir, "access.log.#{day - 1}"), (access_line(day - 1) * 6) + (access_line(day, hour: 0) * 3))
      File.write(File.join(dir, "access.log.#{day}"), (access_line(day) * 5) + (access_line(day + 1, hour: 0) * 2))
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day + 1}.gz")) { |gz| gz.write(access_line(day + 1) * 7) }
      File.write(File.join(dir, 'access.log'), (access_line(day) * 4) + (access_line(day + 2) * 8))

      expect(stats(access_log: dir).report).to include('reached Ruby 1 of 12 requests')
    end

    it 'reads the gzipped dated file when there is no plain one' do
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day - 1}.gz")) { |gz| gz.write(access_line(day, hour: 0) * 2) }
      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 3)

      expect(stats(access_log: dir).report).to include('of 5 requests')
    end

    it 'never reads numbered names such as access.log.0, and counts a hard link or symlink once' do
      dated = File.join(dir, "access.log.#{day}")
      File.write(dated, access_line(day) * 5)
      File.link(dated, File.join(dir, 'access.log.0'))
      File.symlink(dated, File.join(dir, 'access.log.1'))
      File.write(File.join(dir, 'access.log.2'), access_line(day) * 50)

      expect(stats(access_log: dir).report).to include('of 5 requests')
    end

    it 'counts one file once when the undated access.log is a symlink or hard link to a dated file' do
      dated = File.join(dir, "access.log.#{day}")
      File.write(dated, access_line(day) * 5)
      File.symlink(dated, File.join(dir, 'access.log'))

      expect(stats(access_log: dir).report).to include('of 5 requests')

      File.delete(File.join(dir, 'access.log'))
      File.link(dated, File.join(dir, 'access.log'))

      expect(stats(access_log: dir).report).to include('of 5 requests')
    end

    it 'opens each access log file once for a run of several days' do
      write_requests(day - 1, [['GET', '/', 200]])
      [day - 2, day - 1, day, day + 1].each do |d|
        File.write(File.join(dir, "access.log.#{d}"), (access_line(d) * 2) + (access_line(d + 1, hour: 0) * 1))
      end
      File.write(File.join(dir, 'access.log'), access_line(day + 1))
      opened = Hash.new(0)
      allow(File).to receive(:open).and_wrap_original do |original, path, *args, &block|
        opened[path.to_s] += 1 if path.to_s.start_with?(dir)
        original.call(path, *args, &block)
      end

      report = stats(access_log: dir, days: 2).report

      expect(report).to include('2026-12-24  reached Ruby 1 of 3', '2026-12-25  reached Ruby 1 of 3')
      expect(opened.values).to all(eq(1))
      expect(opened.keys).not_to be_empty
    end

    it 'looks in ~/logs/<host>/https from the Site URL, with and without www.' do
      other = File.join(home, 'logs', 'example.com', 'https')
      FileUtils.mkdir_p(other)
      File.write(File.join(other, "access.log.#{day}"), access_line(day) * 4)

      expect(stats(site_url: 'https://www.example.com/').report).to include('of 4 requests')
      expect(stats(site_url: 'https://example.com').report).to include('of 4 requests')
    end

    it 'downcases the host from the Site URL' do
      other = File.join(home, 'logs', 'example.com', 'https')
      FileUtils.mkdir_p(other)
      File.write(File.join(other, "access.log.#{day}"), access_line(day) * 4)

      expect(stats(site_url: 'https://Example.COM').report).to include('of 4 requests')
    end

    it 'ignores a Site URL host that is not a plain hostname' do
      FileUtils.mkdir_p(File.join(home, 'https'))
      File.write(File.join(home, 'https', "access.log.#{day}"), access_line(day) * 4)

      expect(stats(site_url: 'https://..').report).to include('total unknown')
      expect(stats(site_url: 'https://.example.com').report).to include('total unknown')
    end

    it 'uses a single file given as ACCESS_LOG for every day' do
      file = File.join(dir, 'one.log')
      File.write(file, (access_line(day) * 3) + (access_line(day - 1) * 4))
      write_requests(day - 1, [['GET', '/', 200]])

      report = stats(access_log: file, days: 2).report

      expect(report).to include('2026-12-24  reached Ruby 1 of 4', '2026-12-25  reached Ruby 1 of 3')
    end
  end

  describe 'multiple days' do
    it 'prints a row per day, a total, and the top paths for the period' do
      write_requests(day - 1, [['GET', '/api/posts/1/comments', 200], ['GET', '/api/posts/2/comments', 200]])
      write_requests(day, [['GET', '/api/posts/30/comments', 200], ['GET', '/api/auth/me', 200], ['POST', '/api/posts/1/comments', 201]])
      access = File.join(root, 'access.log')
      File.write(access, (access_line(day - 1) * 10) + (access_line(day) * 10))

      report = stats(access_log: access, days: 2).report

      expect(report).to include('2026-12-24  reached Ruby 2 of 10 requests (20.0%)',
                                '2026-12-25  reached Ruby 3 of 10 requests (30.0%)',
                                'Total      reached Ruby 5 of 20 requests (25.0%)',
                                "Top paths reaching Ruby:\n   3  GET /api/posts/:id/comments\n   1  GET /api/auth/me\n   1  POST /api/posts/:id/comments\n")
    end

    it 'collapses numeric segments only under /api/, and shows other paths as they are' do
      write_requests(day, [['GET', '/api/posts/7/comments', 200], ['GET', '/posts/2026', 404], ['GET', '/pages/2026', 404]])

      report = stats.report

      expect(report).to include('1  GET /api/posts/:id/comments', '1  GET /posts/2026', '1  GET /pages/2026')
    end

    it 'shows at most ten paths' do
      write_requests(day, (1..15).map { |n| ['GET', "/p#{n}", 200] })

      expect(stats.report.scan(%r{^ +1  GET /p\d+$}).length).to eq(10)
    end
  end

  describe 'missing logs' do
    it 'still prints the Ruby counts and top paths, says the total is unknown and how to pass ACCESS_LOG' do
      write_requests(day, [['GET', '/health', 200], ['GET', '/health', 200]])

      report = stats.report

      expect(report).to include('2026-12-25  reached Ruby 2 requests (total unknown: no access log found)',
                                '   2  GET /health', 'ACCESS_LOG=')
      expect(report).not_to include('%')
    end

    it 'says so when the request log for a day is missing, with no percentage' do
      access = File.join(root, 'access.log')
      File.write(access, access_line(day) * 3)

      report = stats(access_log: access).report

      expect(report).to include('2026-12-25  no request log for this day (log/requests-2026-12-25.log not found)')
      expect(report).not_to include('%')
    end

    it 'treats an ACCESS_LOG that is neither a file nor a directory as an error naming the path' do
      missing = File.join(root, 'nope')

      expect { stats(access_log: missing) }.to raise_error(described_class::Error, include(missing))
    end

    it 'prints total unknown when ACCESS_LOG is unset and nothing can be discovered' do
      write_requests(day, [['GET', '/', 200]])

      expect(stats.report).to include('total unknown')
    end

    it 'does not divide by zero when the access log has nothing for the day' do
      write_requests(day, [])
      access = File.join(root, 'access.log')
      File.write(access, access_line(day + 1))

      expect(stats(access_log: access).report).to include('reached Ruby 0 of 0 requests (no requests in the access log)')
    end
  end

  describe 'a Ruby count above the access log total' do
    it 'says the access log looks incomplete and keeps that day out of the total share' do
      write_requests(day - 1, [['GET', '/', 200]] * 2)
      write_requests(day, [['GET', '/', 200]] * 5)
      access = File.join(root, 'access.log')
      File.write(access, (access_line(day - 1) * 4) + (access_line(day) * 3))

      report = stats(access_log: access, days: 2).report

      expect(report).to include('2026-12-24  reached Ruby 2 of 4 requests (50.0%)',
                                '2026-12-25  reached Ruby 5 of 3 requests (the access log looks incomplete for this day)',
                                'Total      reached Ruby 2 of 4 requests (50.0%) (days with both logs: 1 of 2)')
      expect(report).not_to include('166')
    end
  end

  describe 'malformed access log lines' do
    it 'counts a line with invalid bytes as malformed in a gzipped log, without raising' do
      write_requests(day, [['GET', '/', 200]])
      access = File.join(root, 'access.log.gz')
      Zlib::GzipWriter.open(access) { |gz| gz.write("#{access_line(day) * 2}bad \xFF\xFE line\n") }

      expect(stats(access_log: access).report).to include('of 2 requests', '1 malformed access log line skipped')
    end

    it 'skips them, counts them and reports how many' do
      write_requests(day, [['GET', '/', 200]])
      access = File.join(root, 'access.log')
      bad_month = %(1.2.3.4 - - [99/Foo/2026:01:00:00 -0800] "GET / HTTP/1.1" 200 1\n)
      File.write(access, [access_line(day) * 2, "garbage\n", bad_month, "\xFF\xFE binary\n", "\n"].join)

      report = stats(access_log: access).report

      expect(report).to include('of 2 requests', '3 malformed access log lines skipped')
    end

    it 'does not mention skipped lines when there are none' do
      write_requests(day, [['GET', '/', 200]])
      access = File.join(root, 'access.log')
      File.write(access, access_line(day))

      expect(stats(access_log: access).report).not_to include('malformed')
    end
  end

  describe 'arguments' do
    it 'parses DATE strictly' do
      expect(described_class.parse_date('2026-12-25')).to eq(day)
      expect { described_class.parse_date('25/12/2026') }.to raise_error(described_class::Error, include('DATE'))
    end

    it 'parses DAYS from 1 to 366' do
      expect([nil, '7', '366'].map { |text| described_class.parse_days(text) }).to eq([1, 7, 366])
    end

    it 'rejects any other DAYS' do
      ['0x', '0', '367', '-1', '1.5', 'abc', ' 3 x'].each do |bad|
        expect { described_class.parse_days(bad) }.to raise_error(described_class::Error, include('DAYS'))
      end
      expect { described_class.new(date: day, days: 0) }.to raise_error(described_class::Error, include('DAYS'))
      expect { described_class.new(date: day, days: 367) }.to raise_error(described_class::Error, include('DAYS'))
    end
  end
end
