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
    MAX_DAYS = 366
    HOSTNAME = /\A[a-z0-9-]+(\.[a-z0-9-]+)*\z/

    Day = Struct.new(:date, :ruby, :total) # nil ruby: no request log; nil total: unknown

    attr_reader :skipped

    # date: the last day of the period; days: how many days end on it.
    # access_log: a file or a directory, else looked for from site_url.
    def initialize(date:, days: 1, access_log: nil, site_url: '', project_root: V7CMS.project_root, home: Dir.home) # rubocop:disable Metrics/ParameterLists
      raise Error, "DAYS must be a whole number from 1 to #{MAX_DAYS}" unless days.is_a?(Integer) && days.between?(1, MAX_DAYS)

      @dates = Array.new(days) { |i| date - (days - 1 - i) }
      @project_root = project_root
      @access_log = explicit_access_log(access_log)
      @search_dirs = search_dirs(site_url.to_s, home)
      @skipped = 0
      @file_counts = {}
      @unreadable = {}
      @files_by_date = {}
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

      value = text.to_s.strip
      ok = value.match?(/\A\d+\z/) && value.to_i.between?(1, MAX_DAYS)
      raise Error, "DAYS must be a whole number from 1 to #{MAX_DAYS} (got #{text.inspect})" unless ok

      value.to_i
    end

    # One Day per date of the period, counted once however often this is called.
    def days
      @days ||= @dates.map { |date| day_for(date) }
    end

    # More requests reached Ruby than the access log holds: the log is missing
    # or has rotated away, so no share can be given.
    def incomplete?(day)
      day.ruby > day.total
    end

    # The plain-text report.
    def report
      days = self.days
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
      return "#{stamp}  reached Ruby #{day.ruby} requests (total unknown: #{unknown_reason(day.date)})" if day.total.nil?

      return "#{stamp}  reached Ruby #{day.ruby} of #{day.total} requests (the access log looks incomplete for this day)" if incomplete?(day)

      "#{stamp}  reached Ruby #{day.ruby} of #{day.total} requests#{percent(day.ruby, day.total)}"
    end

    def unknown_reason(date)
      bad = unreadable_for(date)
      bad.empty? ? 'no access log found' : "could not read #{bad.join(', ')}"
    end

    def total_line(days)
      both = days.select { |day| day.ruby && day.total && !incomplete?(day) }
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
        fields = line.chomp.split("\t").map { |field| field.dup.force_encoding(Encoding::UTF_8).scrub('?') }
        next if fields.length < 4

        count += 1
        @paths["#{fields[1]} #{collapse(fields[2])}"] += 1
      end
      count
    rescue SystemCallError, IOError
      nil
    end

    # Numeric ids under /api/ are one route; elsewhere a number is a real slug.
    def collapse(path)
      path.start_with?('/api/') ? path.gsub(ID_SEGMENT, '/:id') : path
    end

    # ---- access log -------------------------------------------------------

    def explicit_access_log(value)
      return nil if value.to_s.strip.empty?

      path = File.expand_path(value.to_s.strip)
      raise Error, "ACCESS_LOG #{path} is not an existing file or directory" unless File.file?(path) || File.directory?(path)

      path
    end

    def search_dirs(site_url, home)
      host = begin
        URI.parse(site_url).host.to_s.downcase
      rescue URI::InvalidURIError
        ''
      end
      return [] unless host.match?(HOSTNAME)

      [host, host.delete_prefix('www.')].uniq.map { |name| File.join(home, 'logs', name, 'https') }
    end

    # The total for a date: its lines across every file that can hold some.
    # Nil when there is no such file, or when any of them could not be read:
    # part of the day's requests may be in that file, so a sum of the rest
    # would give a share that is too high.
    def count_total(date)
      files = (@files_by_date[date] ||= access_logs_for(date))
      return nil if files.empty?

      counts = files.map { |file| (@file_counts[file[:id]] ||= scan(file))[date] }
      unreadable_for(date).empty? ? counts.sum : nil
    end

    def unreadable_for(date)
      (@files_by_date[date] || []).filter_map { |file| @unreadable[file[:id]] }
    end

    def access_logs_for(date)
      candidates = @access_log ? [@access_log] : @search_dirs
      candidates.each do |candidate|
        return [file_entry(candidate)].compact if File.file?(candidate)
        next unless File.directory?(candidate)

        found = log_files_in(candidate, date)
        return found unless found.empty?
      end
      []
    end

    # Rotation happens about 01:00 local time, so a day's lines are in the
    # previous day's file (its first hour), its own, and the undated access.log
    # (today). The following day's file starts after this day has ended, so it
    # is not read: a problem with it must not hide this day's total. Numbered
    # names such as access.log.0 only repeat a dated file.
    def log_files_in(dir, date)
      names = [-1, 0].filter_map { |offset| dated_name(dir, date + offset) }
      names << File.join(dir, 'access.log')
      entries = names.filter_map { |path| file_entry(path) }
      entries.uniq { |entry| entry[:id] }
    end

    def dated_name(dir, date)
      base = File.join(dir, "access.log.#{date.strftime('%Y-%m-%d')}")
      [base, "#{base}.gz"].find { |path| File.file?(path) }
    end

    # Identity by device and inode, so a symlink or hard link counts once.
    def file_entry(path)
      return nil unless File.file?(path)

      stat = File.stat(path)
      { path: path, id: [stat.dev, stat.ino] }
    rescue SystemCallError
      nil
    end

    # One pass over a file, counting lines for every day of the period by each
    # line's own timestamp. A file that cannot be read is remembered by name.
    # Lines are read as bytes, so a bad byte sequence is a malformed line, not
    # an error.
    def scan(file)
      counts = Hash.new(0)
      wanted = @dates.to_h { |date| [date, true] }
      each_line(file[:path]) do |line|
        line = line.b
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
      @unreadable[file[:id]] = File.basename(file[:path])
      Hash.new(0)
    end

    def each_line(path, &)
      File.open(path, 'rb') do |file|
        if path.end_with?('.gz')
          Zlib::GzipReader.new(file).each_line(&)
        else
          file.each_line(&)
        end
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
