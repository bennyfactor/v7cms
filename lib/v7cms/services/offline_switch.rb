# frozen_string_literal: true

require 'time'

module V7CMS
  # Takes a site offline and brings it back. The switch is a file in the
  # project root: while it exists, the generated .htaccess makes Apache answer
  # every request outside error/ with 503 and the site's offline page. Apache
  # does that by itself, so the switch works when the app does not, and
  # flipping it needs no restart and no new .htaccess.
  class OfflineSwitch
    FLAG_NAME = 'offline.flag'
    # The condition the generated .htaccess tests (see htaccess.template).
    RULE = %r{\ARewriteCond\s+%\{DOCUMENT_ROOT\}/#{Regexp.escape(FLAG_NAME)}\s+-f\z}

    # This file is loaded by the rake tasks without the rest of the gem, so
    # that a site whose app no longer starts can still be switched: it must
    # not depend on anything else in V7CMS.
    def initialize(project_root:)
      @project_root = project_root
    end

    def flag_path
      File.join(@project_root, FLAG_NAME)
    end

    def offline?
      File.file?(flag_path)
    end

    # Creates the flag file. Taking an offline site offline again keeps the
    # file, and with it the time the site went offline.
    def offline!
      File.open(flag_path, File::WRONLY | File::CREAT | File::EXCL, 0o644) do |file|
        file.write("offline since #{Time.now.iso8601}\n")
      end
      true
    rescue Errno::EEXIST
      true
    end

    def online!
      File.delete(flag_path)
      true
    rescue Errno::ENOENT
      true
    end

    # Whether the project's .htaccess has the rule that reads the flag file. A
    # .htaccess generated before the switch existed does not, and the flag file
    # then changes nothing until the file is regenerated.
    def wired?
      lines = File.readlines(File.join(@project_root, '.htaccess')).map(&:strip)
      lines.each_index.any? { |index| lines[index].match?(RULE) && answers_unavailable?(lines, index + 1) }
    rescue SystemCallError, IOError
      false
    end

    private

    # The condition only counts when the rule it belongs to answers 503: the
    # next line that is not another condition, a comment or blank.
    def answers_unavailable?(lines, from)
      rule = lines.drop(from).find { |line| !line.empty? && !line.start_with?('#', 'RewriteCond') }
      rule.to_s.match?(/\ARewriteRule\s+\S+\s+-\s+\[R=503[,\]]/)
    end
  end
end
