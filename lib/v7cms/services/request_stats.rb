# frozen_string_literal: true

require 'date'
require 'zlib'
require 'uri'

module V7CMS
  # Works out what share of a site's requests reached Ruby: the lines in the
  # request log (see RequestLog) against the lines in Apache's access log.
  # Logs are read line by line; nothing is loaded whole.
  class RequestStats
    class Error < StandardError; end

    TOP_PATHS = 10
    MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze
    # The start of an Apache combined-format line: host, ident, user, [stamp].
    # The stamp is in the server's local time, and so is the request log's day.
    ACCESS_LINE = %r{\A\S+ \S+ \S+ \[(\d{2})/([A-Za-z]{3})/(\d{4}):\d{2}:\d{2}:\d{2} [+-]\d{4}\] "}
    ID_SEGMENT = %r{/\d+(?=/|\z)}

    Day = Struct.new(:date, :ruby, :total) # nil ruby: no request log; nil total: unknown

    attr_reader :skipped

    # date: the last day of the period; days: how many days end on it.
    # access_log: a file or a directory, else looked for from site_url.
    def initialize(date:, days: 1, access_log: nil, site_url: '', project_root: V7CMS.project_root, home: Dir.home) # rubocop:disable Metrics/ParameterLists
      raise Error, 'DAYS must be a whole number of 1 or more' unless days.is_a?(Integer) && days >= 1

      @dates = Array.new(days) { |i| date - (days - 1 - i) }
      @project_root = project_root
      @access_log = access_log.to_s.strip.empty? ? nil : access_log
      @search_dirs = search_dirs(site_url.to_s, home)
      @skipped = 0
      @file_counts = {}
      @paths = Hash.new(0)
    end

    # Parse DATE=YYYY-MM-DD strictly.
    def self.parse_date(text)
      Date.iso8601(text.to_s)
    rescue Date::Error
      raise Error, "DATE must look like 2026-12-25 (got #{text.to_s.inspect})"
    end

    def self.parse_days(text)
      return 1 if text.to_s.strip.empty?
      raise Error, "DAYS must be a whole number of 1 or more (got #{text.inspect})" unless text.to_s.strip.match?(/\A\d+\z/)

      text.to_i
    end

    # The plain-text report.
    def report
      days = @dates.map { |date| day_for(date) }
      out = days.map { |day| day_line(day) }
      out << total_line(days) if days.length > 1
      out << "#{@skipped} malformed access log #{@skipped == 1 ? 'line' : 'lines'} skipped" if @skipped.positive?
      out << '' << paths_section
      out << access_log_hint if days.any? { |day| day.total.nil? }
      "#{out.join("\n")}\n"
    end

    private

    def day_for(date)
      Day.new(date, count_ruby(date), count_total(date))
    end

    def day_line(day)
      stamp = day.date.strftime('%Y-%m-%d')
      return "#{stamp}  no request log for this day (#{relative_log_path(day.date)} not found)" if day.ruby.nil?
      return "#{stamp}  reached Ruby #{day.ruby} requests (total unknown: no access log found)" if day.total.nil?

      "#{stamp}  reached Ruby #{day.ruby} of #{day.total} requests#{percent(day.ruby, day.total)}"
    end

    def total_line(days)
      both = days.select { |day| day.ruby && day.total }
      ruby = both.sum(&:ruby)
      total = both.sum(&:total)
      suffix = both.length == days.length ? '' : " (days with both logs: #{both.length} of #{days.length})"
      "Total      reached Ruby #{ruby} of #{total} requests#{percent(ruby, total)}#{suffix}"
    end

    def percent(ruby, total)
      return ' (no requests in the access log)' if total.zero?

      format(' (%.1f%%)', ruby * 100.0 / total)
    end

    def paths_section
      return "Top paths reaching Ruby:\n  none" if @paths.empty?

      top = @paths.sort_by { |path, count| [-count, path] }.first(TOP_PATHS)
      (['Top paths reaching Ruby:'] + top.map { |path, count| format('%4d  %s', count, path) }).join("\n")
    end

    def access_log_hint
      'Total requests unknown for some days. Pass ACCESS_LOG=<access log file or directory>, ' \
        'for example ACCESS_LOG=~/logs/example.com/https'
    end

    # ---- request log ------------------------------------------------------

    def relative_log_path(date)
      "log/requests-#{date.strftime('%Y-%m-%d')}.log"
    end

    def count_ruby(date)
      path = File.join(@project_root, relative_log_path(date))
      return nil unless File.file?(path)

      count = 0
      File.foreach(path, mode: 'rb') do |line|
        fields = line.chomp.split("\t")
        next if fields.length < 4

        count += 1
        @paths["#{fields[1]} #{collapse(fields[2])}"] += 1
      end
      count
    rescue SystemCallError, IOError
      nil
    end

    def collapse(path)
      path.gsub(ID_SEGMENT, '/:id')
    end

    # ---- access log -------------------------------------------------------

    def search_dirs(site_url, home)
      host = begin
        URI.parse(site_url).host
      rescue URI::InvalidURIError
        nil
      end
      return [] if host.to_s.empty?

      [host, host.delete_prefix('www.')].uniq.map { |name| File.join(home, 'logs', name, 'https') }
    end

    def count_total(date)
      path = access_log_for(date)
      return nil unless path

      counts = (@file_counts[path] ||= scan(path))
      counts[date]
    end

    def access_log_for(date)
      candidates = @access_log ? [File.expand_path(@access_log)] : @search_dirs
      candidates.each do |candidate|
        return candidate if File.file?(candidate)
        next unless File.directory?(candidate)

        found = log_in_directory(candidate, date)
        return found if found
      end
      nil
    end

    def log_in_directory(dir, date)
      stamp = date.strftime('%Y-%m-%d')
      %W[access.log.#{stamp} access.log.#{stamp}.gz access.log].map { |name| File.join(dir, name) }.find { |p| File.file?(p) }
    end

    # One pass over a file, counting lines for every day of the period by each
    # line's own timestamp. Unreadable files count as no access log.
    def scan(path)
      counts = Hash.new(0)
      wanted = @dates.to_h { |date| [date, true] }
      each_line(path) do |line|
        next if line.strip.empty?

        date = line_date(line)
        if date.nil?
          @skipped += 1
        elsif wanted[date]
          counts[date] += 1
        end
      end
      counts
    rescue SystemCallError, IOError, Zlib::Error
      Hash.new(nil)
    end

    def each_line(path, &)
      if path.end_with?('.gz')
        Zlib::GzipReader.open(path) { |gz| gz.each_line(&) }
      else
        File.foreach(path, mode: 'rb', &)
      end
    end

    def line_date(line)
      match = ACCESS_LINE.match(line)
      return nil unless match

      month = MONTHS.index(match[2])
      return nil unless month

      Date.new(match[3].to_i, month + 1, match[1].to_i)
    rescue Date::Error
      nil
    end
  end
end
