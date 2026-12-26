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

    it 'prefers the dated file, then the gzipped dated file, then the undated one' do
      File.write(File.join(dir, 'access.log'), access_line(day) * 9)
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day}.gz")) { |gz| gz.write(access_line(day) * 4) }

      expect(stats(access_log: dir).report).to include('of 4 requests')

      File.write(File.join(dir, "access.log.#{day}"), access_line(day) * 2)

      expect(stats(access_log: dir).report).to include('of 2 requests')
    end

    it 'reads a gzipped access log' do
      Zlib::GzipWriter.open(File.join(dir, "access.log.#{day}.gz")) { |gz| gz.write(access_line(day) * 5) }

      expect(stats(access_log: dir).report).to include('reached Ruby 1 of 5 requests (20.0%)')
    end

    it 'filters the undated access.log by date' do
      File.write(File.join(dir, 'access.log'), (access_line(day) * 2) + (access_line(day + 1) * 6))

      expect(stats(access_log: dir).report).to include('of 2 requests')
    end

    it 'looks in ~/logs/<host>/https from the Site URL, with and without www.' do
      other = File.join(home, 'logs', 'example.com', 'https')
      FileUtils.mkdir_p(other)
      File.write(File.join(other, "access.log.#{day}"), access_line(day) * 4)

      expect(stats(site_url: 'https://www.example.com/').report).to include('of 4 requests')
      expect(stats(site_url: 'https://example.com').report).to include('of 4 requests')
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

    it 'treats an ACCESS_LOG path that does not exist as no access log' do
      write_requests(day, [['GET', '/', 200]])

      expect(stats(access_log: File.join(root, 'nope')).report).to include('total unknown')
    end

    it 'does not divide by zero when the access log has nothing for the day' do
      write_requests(day, [['GET', '/', 200]])
      access = File.join(root, 'access.log')
      File.write(access, access_line(day + 1))

      expect(stats(access_log: access).report).to include('reached Ruby 1 of 0 requests (no requests in the access log)')
    end
  end

  describe 'malformed access log lines' do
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
      expect { described_class.parse_date('25/12/2026') }.to raise_error(described_class::Error, /DATE/)
    end

    it 'parses DAYS' do
      expect(described_class.parse_days(nil)).to eq(1)
      expect(described_class.parse_days('7')).to eq(7)
      expect { described_class.parse_days('0x') }.to raise_error(described_class::Error, /DAYS/)
      expect { described_class.new(date: day, days: 0) }.to raise_error(described_class::Error, /DAYS/)
    end
  end
end
