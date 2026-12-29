# frozen_string_literal: true

require 'fileutils'
require 'date'

module V7CMS
  # One line per request the app handles, so `rake v7cms:stats` can say how
  # many of a site's requests reached Ruby. The file holds nothing personal: no
  # IP address, user agent, referrer, query string or user id.
  #
  #   <project_root>/log/requests-YYYY-MM-DD.log
  #   2026-12-26T09:05:07-08:00<TAB>GET<TAB>/posts/hello<TAB>200[<TAB>handed-back]
  #
  # A 404 the app handed back to Apache is logged as 404 (what the visitor gets)
  # with the marker as a fifth column.
  class RequestLog
    HANDED_BACK = 'handed-back'
    MAX_PATH = 200
    MAX_METHOD = 10
    RETENTION_DAYS = 30
    RETENTION_ENV = 'V7CMS_REQUEST_LOG_DAYS'
    OFF_VALUES = %w[0 false off].freeze
    ON_VALUES = %w[1 true on].freeze
    FILE_PATTERN = /\Arequests-(\d{4}-\d{2}-\d{2})\.log\z/
    # Control characters, plus the Unicode line and paragraph separators and NEL.
    UNSAFE = /[[:cntrl:]\u2028\u2029\u0085]/

    # Rack middleware that sits inside the app's own stack. It reads the status
    # from the response triplet, so it sees the final answer however the request
    # ended: a route, halt, a redirect, an error handler, or the 404 hand-back
    # (a 200 with a Location header). A request that raises is logged as 500 and
    # the exception goes on to whoever handles it.
    class Middleware
      def initialize(app)
        @app = app
      end

      def call(env)
        status, headers, body = @app.call(env)
        RequestLog.record(env, status, headers)
        [status, headers, body]
      rescue StandardError
        RequestLog.record(env, 500, {})
        raise
      end
    end

    @mutex = Mutex.new
    @warned = false
    @retention_warned = false
    @pruned_on = nil

    class << self
      # Forget what this process has done (the warning, the daily clean-up).
      def reset!
        @mutex.synchronize do
          @warned = false
          @retention_warned = false
          @pruned_on = nil
        end
      end

      # Off when V7CMS_REQUEST_LOG is 0, false or off. In the test environment
      # it stays off unless the variable asks for it, so the suite never writes
      # into the repository.
      def enabled?
        value = ENV['V7CMS_REQUEST_LOG'].to_s.strip.downcase
        return false if OFF_VALUES.include?(value)
        return ON_VALUES.include?(value) if ENV['RACK_ENV'] == 'test'

        true
      end

      # How many days of request logs to keep: V7CMS_REQUEST_LOG_DAYS, default
      # 30. Zero keeps them forever. Anything that is not a whole number of 0 or
      # more falls back to 30, with one warning per process.
      def retention_days
        value = ENV[RETENTION_ENV].to_s.strip
        return RETENTION_DAYS if value.empty?
        return value.to_i if value.match?(/\A\d+\z/)

        warn_retention(value)
        RETENTION_DAYS
      end

      def directory
        File.join(V7CMS.project_root, 'log')
      end

      def path_for(date)
        File.join(directory, "requests-#{date.strftime('%Y-%m-%d')}.log")
      end

      # Never raises: a logging problem must not cost anyone a page.
      def record(env, status, headers)
        return unless enabled?
        return if env['v7cms.static_build']

        now = Time.now
        write(now, line_for(env, status, headers, now))
      rescue StandardError => e
        warn_once(e)
      end

      private

      def line_for(env, status, headers, now)
        handed_back = status.to_i == 200 ? handed_back_status(headers) : nil
        fields = [now.iso8601, clean(env['REQUEST_METHOD'], MAX_METHOD), clean(request_path(env), MAX_PATH),
                  handed_back || status.to_i,]
        fields << HANDED_BACK if handed_back
        "#{fields.join("\t")}\n"
      end

      # PATH_INFO is what the app routes on. SCRIPT_NAME may be /index.fcgi
      # behind the production rewrite, which is not part of the visitor's path.
      def request_path(env)
        path = env['PATH_INFO'].to_s
        path.empty? ? '/' : path
      end

      # The status Apache will answer when the app handed the request back, or
      # nil when it did not.
      def handed_back_status(headers)
        location = headers.find { |name, _| name.to_s.casecmp?('location') }&.last
        {
          V7CMS::Application::NOT_FOUND_HANDBACK_PATH => 404,
          V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH => 401,
          V7CMS::Application::FORBIDDEN_HANDBACK_PATH => 403,
          V7CMS::Application::BAD_REQUEST_HANDBACK_PATH => 400,
          V7CMS::Application::SERVER_ERROR_HANDBACK_PATH => 500,
        }[location]
      end

      def clean(value, limit)
        text = value.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')
        text.gsub(UNSAFE, '')[0, limit]
      end

      def write(now, line)
        path = path_for(now)
        FileUtils.mkdir_p(File.dirname(path))
        File.open(path, 'a') { |file| file.write(line) }
        prune_once(now.to_date)
      end

      def prune_once(today)
        run = @mutex.synchronize do
          next false if @pruned_on == today

          @pruned_on = today
          true
        end
        prune(today) if run
      end

      # A tidy-up problem is not a write failure: skip what cannot be swept and
      # say nothing, so the warning stays for the log itself.
      def prune(today)
        days = retention_days
        return if days.zero?

        cutoff = today - days
        Dir.children(directory).each { |name| prune_file(name, cutoff) }
      rescue SystemCallError
        nil
      end

      def prune_file(name, cutoff)
        match = FILE_PATTERN.match(name)
        return unless match && Date.strptime(match[1], '%Y-%m-%d') < cutoff

        File.delete(File.join(directory, name))
      rescue Date::Error, SystemCallError
        nil
      end

      def warn_retention(value)
        first = @mutex.synchronize do
          next false if @retention_warned

          @retention_warned = true
        end
        warn "v7cms: #{RETENTION_ENV} must be a whole number of days, 0 or more (got #{value.inspect}); keeping 30 days" if first
      end

      def warn_once(error)
        first = @mutex.synchronize do
          next false if @warned

          @warned = true
        end
        warn "v7cms: request log not written (#{error.class}: #{error.message}); further failures are not reported" if first
      end
    end
  end
end
