# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe V7CMS::RequestLog do
  let(:root) { Dir.mktmpdir('v7cms-request-log') }
  let(:log_dir) { File.join(root, 'log') }
  let(:now) { Time.new(2026, 12, 26, 9, 5, 7, '-08:00') }
  let(:today_file) { File.join(log_dir, 'requests-2026-12-26.log') }

  around do |example|
    saved = ENV.fetch('V7CMS_REQUEST_LOG', nil)
    ENV['V7CMS_REQUEST_LOG'] = '1'
    described_class.reset!
    example.run
  ensure
    saved.nil? ? ENV.delete('V7CMS_REQUEST_LOG') : ENV['V7CMS_REQUEST_LOG'] = saved
    described_class.reset!
    FileUtils.rm_rf(root)
  end

  before do
    allow(V7CMS).to receive(:project_root).and_return(root)
    allow(Time).to receive(:now).and_return(now)
  end

  def env_for(path, method: 'GET', **extra)
    Rack::MockRequest.env_for(path, method: method, **extra)
  end

  def lines
    File.exist?(today_file) ? File.readlines(today_file, chomp: true) : []
  end

  describe '.record' do
    it 'appends one tab-separated line: local ISO 8601 time, method, path, status' do
      described_class.record(env_for('/posts/hello'), 200, {})

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/posts/hello\t200"])
    end

    it 'creates log/ on demand and appends to the same day file' do
      expect(File).not_to exist(log_dir)

      described_class.record(env_for('/a'), 200, {})
      described_class.record(env_for('/b', method: 'POST'), 201, {})

      expect(lines.map { |l| l.split("\t")[1..] }).to eq([%w[GET /a 200], %w[POST /b 201]])
    end

    it 'records the path the app routes on, not SCRIPT_NAME (FastCGI runs as /index.fcgi)' do
      described_class.record(env_for('/posts/hello', 'SCRIPT_NAME' => '/index.fcgi'), 200, {})

      expect(lines.first.split("\t")[2]).to eq('/posts/hello')
    end

    it 'records an empty PATH_INFO as /' do
      env = env_for('/x')
      env['PATH_INFO'] = ''
      described_class.record(env, 200, {})

      expect(lines.first.split("\t")[2]).to eq('/')
    end

    it 'never records the query string, IP address, user agent, referrer or cookies' do
      env = env_for('/search?q=secret&token=abc', 'REMOTE_ADDR' => '203.0.113.9',
                                                  'HTTP_USER_AGENT' => 'Mozilla/9 Private',
                                                  'HTTP_REFERER' => 'https://example.org/where',
                                                  'HTTP_COOKIE' => 'rack.session=zzz',
                                                  'HTTP_X_FORWARDED_FOR' => '198.51.100.4')
      described_class.record(env, 200, {})

      content = File.read(today_file)
      expect(content).to include("\t/search\t")
      %w[secret token q= 203.0.113.9 198.51.100.4 Mozilla Private example.org rack.session zzz].each do |leak|
        expect(content).not_to include(leak)
      end
    end

    it 'marks a 404 that was handed back to Apache, and logs the 404 Apache will answer' do
      headers = { 'Location' => V7CMS::Application::NOT_FOUND_HANDBACK_PATH }
      described_class.record(env_for('/posts/missing'), 200, headers)

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/posts/missing\t404\thanded-back"])
    end

    it 'marks a 401 that was handed back to Apache, and logs the 401 Apache will answer' do
      headers = { 'Location' => V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH }
      described_class.record(env_for('/api/posts'), 200, headers)

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/api/posts\t401\thanded-back"])
    end

    it 'marks a 400 that was handed back to Apache, and logs the 400 Apache will answer' do
      headers = { 'Location' => V7CMS::Application::BAD_REQUEST_HANDBACK_PATH }
      described_class.record(env_for('/pages/x'), 200, headers)

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/pages/x\t400\thanded-back"])
    end

    it 'marks a 500 that was handed back to Apache, and logs the 500 Apache will answer' do
      headers = { 'Location' => V7CMS::Application::SERVER_ERROR_HANDBACK_PATH }
      described_class.record(env_for('/feed/rss'), 200, headers)

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/feed/rss\t500\thanded-back"])
    end

    it 'marks a 403 that was handed back to Apache, and logs the 403 Apache will answer' do
      headers = { 'Location' => V7CMS::Application::FORBIDDEN_HANDBACK_PATH }
      described_class.record(env_for('/auth/google_oauth2/callback'), 200, headers)

      expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/auth/google_oauth2/callback\t403\thanded-back"])
    end

    it 'does not mark an ordinary 200 or a redirect that has a Location header' do
      described_class.record(env_for('/admin'), 302, { 'Location' => '/admin/' })
      described_class.record(env_for('/'), 200, { 'location' => '/elsewhere' })

      expect(lines.map { |l| l.split("\t").length }).to eq([4, 4])
    end

    it 'finds the hand-back Location header whatever its case' do
      described_class.record(env_for('/x'), 200, { 'location' => V7CMS::Application::NOT_FOUND_HANDBACK_PATH })

      expect(lines.first).to end_with("\t404\thanded-back")
    end

    it 'skips requests made by the static builder' do
      described_class.record(env_for('/posts/hello', 'v7cms.static_build' => true), 200, {})

      expect(File).not_to exist(log_dir)
    end

    describe 'path sanitising' do
      it 'removes newlines, tabs and other control characters so one request is one line' do
        described_class.record(env_for('/a'), 200, {}) # warm the file
        env = env_for('/x')
        env['PATH_INFO'] = "/evil\n2026-12-26T00:00:00-08:00\tGET\t/fake\t200\r\u0000\u001b[31m"
        described_class.record(env, 404, {})

        expect(lines.length).to eq(2)
        expect(lines.last.split("\t").length).to eq(4)
        expect(lines.last).to include('/evil2026-12-26T00:00:00-08:00GET/fake200[31m')
      end

      it 'removes Unicode line separators' do
        env = env_for('/x')
        env['PATH_INFO'] = "/a\u2028b\u2029c\u0085d"
        described_class.record(env, 200, {})

        expect(lines).to eq(["2026-12-26T09:05:07-08:00\tGET\t/abcd\t200"])
      end

      it 'caps the path at 200 characters' do
        described_class.record(env_for("/#{'a' * 500}"), 404, {})

        path = lines.first.split("\t")[2]
        expect(path.length).to eq(200)
      end

      it 'copes with bytes that are not valid UTF-8' do
        env = env_for('/x')
        env['PATH_INFO'] = "/bad\xFF\xFEpath".b
        described_class.record(env, 404, {})

        expect(lines.length).to eq(1)
        expect(lines.first.valid_encoding?).to be(true)
      end

      it 'sanitises the method too' do
        env = env_for('/x')
        env['REQUEST_METHOD'] = "GE\nT#{'X' * 50}"
        described_class.record(env, 400, {})

        expect(lines.length).to eq(1)
        expect(lines.first.split("\t")[1].length).to be <= 10
      end
    end

    describe 'the off switch' do
      %w[0 false off OFF False].each do |value|
        it "writes nothing when V7CMS_REQUEST_LOG is #{value}" do
          ENV['V7CMS_REQUEST_LOG'] = value
          described_class.record(env_for('/'), 200, {})

          expect(File).not_to exist(log_dir)
        end
      end

      it 'is off in the test environment unless a spec turns it on' do
        ENV.delete('V7CMS_REQUEST_LOG')
        described_class.record(env_for('/'), 200, {})

        expect(File).not_to exist(log_dir)
      end
    end

    describe 'when the write fails' do
      before { allow(File).to receive(:open).and_call_original }

      it 'does not raise, and warns once per process' do
        allow(File).to receive(:open).with(today_file, 'a').and_raise(Errno::EACCES)

        expect do
          3.times { described_class.record(env_for('/'), 200, {}) }
        end.to output(/request log/i).to_stderr
        expect { described_class.record(env_for('/'), 200, {}) }.not_to output.to_stderr
      end

      it 'also survives a full disk and an unwritable directory' do
        allow(File).to receive(:open).with(today_file, 'a').and_raise(Errno::ENOSPC)
        allow(FileUtils).to receive(:mkdir_p).and_raise(Errno::EACCES)

        expect { described_class.record(env_for('/'), 200, {}) }.to output.to_stderr
      end
    end

    describe 'retention' do
      def make_log(date)
        FileUtils.mkdir_p(log_dir)
        path = File.join(log_dir, "requests-#{date}.log")
        File.write(path, "x\n")
        path
      end

      it 'deletes request logs older than 30 days and nothing else' do
        old = make_log('2026-11-25')
        edge = make_log('2026-11-26')
        recent = make_log('2026-12-20')
        other = File.join(log_dir, 'production.log')
        notes = File.join(log_dir, 'requests-notes.txt')
        File.write(other, 'keep')
        File.write(notes, 'keep')

        described_class.record(env_for('/'), 200, {})

        expect(File).not_to exist(old)
        expect([edge, recent, other, notes, today_file]).to all(satisfy { |f| File.exist?(f) })
      end

      it 'runs once per process per day, not per request' do
        described_class.record(env_for('/'), 200, {})
        stale = make_log('2026-01-01')
        described_class.record(env_for('/'), 200, {})

        expect(File).to exist(stale)

        allow(Time).to receive(:now).and_return(now + 86_400)
        described_class.record(env_for('/'), 200, {})

        expect(File).not_to exist(stale)
      end

      it 'does not fail the request when a file cannot be deleted' do
        make_log('2026-01-01')
        allow(File).to receive(:delete).and_raise(Errno::EACCES)

        expect { described_class.record(env_for('/'), 200, {}) }.not_to raise_error
        expect(lines.length).to eq(1)
      end

      it 'skips a file whose name looks like a log but is not a real date, and still sweeps the rest' do
        impossible = make_log('2026-02-30')
        old = make_log('2026-01-01')

        expect { described_class.record(env_for('/'), 200, {}) }.not_to output.to_stderr
        expect(File).to exist(impossible)
        expect(File).not_to exist(old)
        expect(lines.length).to eq(1)
      end

      it 'carries on past a file it cannot delete, without reporting a write failure' do
        stuck = make_log('2026-01-01')
        other = make_log('2026-01-02')
        allow(File).to receive(:delete).and_wrap_original do |original, path|
          raise Errno::EACCES if path == stuck

          original.call(path)
        end

        expect { described_class.record(env_for('/'), 200, {}) }.not_to output.to_stderr
        expect(File).to exist(stuck)
        expect(File).not_to exist(other)
      end

      it 'leaves stats-history.tsv alone' do
        make_log('2026-01-01')
        history = File.join(log_dir, 'stats-history.tsv')
        File.write(history, "date\treached_ruby\ttotal\tshare_percent\n")

        described_class.record(env_for('/'), 200, {})

        expect(File.read(history)).to eq("date\treached_ruby\ttotal\tshare_percent\n")
      end

      describe 'V7CMS_REQUEST_LOG_DAYS' do
        around do |example|
          saved = ENV.fetch('V7CMS_REQUEST_LOG_DAYS', nil)
          example.run
        ensure
          saved.nil? ? ENV.delete('V7CMS_REQUEST_LOG_DAYS') : ENV['V7CMS_REQUEST_LOG_DAYS'] = saved
        end

        it 'keeps 30 days when it is unset or empty' do
          ENV.delete('V7CMS_REQUEST_LOG_DAYS')
          expect(described_class.retention_days).to eq(30)

          ENV['V7CMS_REQUEST_LOG_DAYS'] = ''
          expect(described_class.retention_days).to eq(30)
        end

        it 'keeps a 100-day-old file when set to 365' do
          ENV['V7CMS_REQUEST_LOG_DAYS'] = '365'
          old = make_log('2026-09-17')
          older = make_log('2025-12-01')

          described_class.record(env_for('/'), 200, {})

          expect(File).to exist(old)
          expect(File).not_to exist(older)
        end

        it 'keeps everything when set to 0' do
          ENV['V7CMS_REQUEST_LOG_DAYS'] = '0'
          ancient = make_log('2001-01-01')

          described_class.record(env_for('/'), 200, {})

          expect(File).to exist(ancient)
        end

        it 'falls back to 30 and warns once per process for a bad value' do
          ENV['V7CMS_REQUEST_LOG_DAYS'] = 'forever'
          old = make_log('2026-01-01')

          expect { described_class.record(env_for('/'), 200, {}) }.to output(include('V7CMS_REQUEST_LOG_DAYS')).to_stderr
          expect(File).not_to exist(old)
          expect { 3.times { described_class.retention_days } }.not_to output.to_stderr
        end

        it 'treats a negative number or a fraction as bad' do
          %w[-5 1.5 10d].each do |value|
            described_class.reset!
            ENV['V7CMS_REQUEST_LOG_DAYS'] = value

            expect { expect(described_class.retention_days).to eq(30) }.to output(include(value)).to_stderr
          end
        end
      end

      it 'keeps the write-failure warning for write failures after a sweep problem' do
        make_log('2026-01-01')
        allow(File).to receive(:delete).and_raise(Errno::EACCES)
        described_class.record(env_for('/'), 200, {})
        allow(File).to receive(:open).with(today_file, 'a').and_raise(Errno::EACCES)

        expect { described_class.record(env_for('/'), 200, {}) }.to output(include('request log not written')).to_stderr
      end
    end
  end

  describe 'the middleware' do
    let(:inner) { instance_double(Proc) }

    it 'logs a request that raised as 500 and re-raises' do
      allow(inner).to receive(:call).and_raise(StandardError, 'boom')

      expect { V7CMS::RequestLog::Middleware.new(inner).call(env_for('/boom')) }.to raise_error(StandardError, 'boom')
      expect(lines.first).to end_with("\t/boom\t500")
    end

    it 'lets an Interrupt through without a log line' do
      allow(inner).to receive(:call).and_raise(Interrupt)

      expect { V7CMS::RequestLog::Middleware.new(inner).call(env_for('/x')) }.to raise_error(Interrupt)
      expect(File).not_to exist(today_file)
    end
  end

  describe 'enabled?' do
    it 'is on when the variable is unset outside the test environment' do
      ENV.delete('V7CMS_REQUEST_LOG')
      stub_const('ENV', ENV.to_h.merge('RACK_ENV' => 'production'))

      expect(described_class.enabled?).to be(true)
    end
  end
end
