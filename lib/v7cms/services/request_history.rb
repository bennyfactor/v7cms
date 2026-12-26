# frozen_string_literal: true

require 'fileutils'

module V7CMS
  # Keeps the per-day figures from RequestStats in log/stats-history.tsv, so
  # they outlive the raw request logs. The file holds only dates and counts.
  #
  #   date<TAB>reached_ruby<TAB>total<TAB>share_percent
  #   2026-12-25<TAB>5<TAB>100<TAB>5.0
  #
  # total and share_percent are empty when the total is unknown or the access
  # log looks incomplete for the day. Recording a date again replaces its row,
  # except that a row with a total is never replaced by one without. Lines this
  # class cannot read are kept as they are, after the header.
  class RequestHistory
    class Error < StandardError; end

    FILE_NAME = 'stats-history.tsv'
    LOCK_NAME = 'stats-history.lock'
    HEADER = "date\treached_ruby\ttotal\tshare_percent"
    ROW = /\A(\d{4}-\d{2}-\d{2})\t(\d+)\t(\d*)\t([\d.]*)\z/n

    def initialize(stats:, project_root: V7CMS.project_root)
      @stats = stats
      @project_root = project_root
    end

    def path
      File.join(@project_root, 'log', FILE_NAME)
    end

    # Saves the period's figures and returns the rows for its dates, as
    # written or kept, without the header. Raises Error when the file cannot
    # be read or written.
    def record
      fresh = @stats.days.filter_map { |day| row_for(day) }
      with_lock do
        rows, others = read_existing
        fresh.each { |date, row| rows[date] = row unless keeps_existing?(rows[date], row) }
        write(others, rows)
        @stats.days.filter_map { |day| rows[date_key(day.date)] }
      end
    end

    private

    # Two runs at once (cron and a person) would each read the old file and
    # the later rename would drop the other's rows. The lock is a separate
    # file that is never removed or renamed, so every run locks the same one.
    def with_lock
      FileUtils.mkdir_p(File.dirname(path))
      File.open(File.join(File.dirname(path), LOCK_NAME), File::RDWR | File::CREAT, 0o644) do |lock|
        lock.flock(File::LOCK_EX)
        yield
      end
    rescue SystemCallError, IOError => e
      raise Error, "could not lock #{path} (#{e.message})"
    end

    def date_key(date)
      date.strftime('%Y-%m-%d')
    end

    def row_for(day)
      return nil if day.ruby.nil?

      key = date_key(day.date)
      return [key, "#{key}\t#{day.ruby}\t\t"] if day.total.nil? || @stats.incomplete?(day)

      share = day.total.zero? ? '' : format('%.1f', day.ruby * 100.0 / day.total)
      [key, "#{key}\t#{day.ruby}\t#{day.total}\t#{share}"]
    end

    # A row that has a total is not replaced by one that has none.
    def keeps_existing?(old, fresh)
      !old.nil? && total_of(old) != '' && total_of(fresh) == ''
    end

    def total_of(row)
      row.split("\t", -1)[2].to_s
    end

    # Parsed rows by date, and every other line (header aside) in file order.
    def read_existing
      rows = {}
      others = []
      return [rows, others] unless File.file?(path)

      File.binread(path).split("\n").each do |line|
        line = line.chomp("\r")
        next if line == HEADER || line.strip.empty?

        match = ROW.match(line)
        match ? rows[match[1].dup.force_encoding(Encoding::UTF_8)] = line.dup.force_encoding(Encoding::UTF_8) : others << line
      end
      [rows, others]
    rescue SystemCallError, IOError => e
      raise Error, "could not read #{path} (#{e.message})"
    end

    def write(others, rows)
      lines = [HEADER] + others + rows.sort.map(&:last)
      temp = File.join(File.dirname(path), ".#{FILE_NAME}.#{Process.pid}.tmp")
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(temp, "#{lines.join("\n")}\n")
      File.rename(temp, path)
    rescue SystemCallError, IOError => e
      raise Error, "could not write #{path} (#{e.message})"
    ensure
      FileUtils.rm_f(temp) if temp
    end
  end
end
