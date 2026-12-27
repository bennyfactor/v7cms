# frozen_string_literal: true

require 'fileutils'

module V7CMS
  # The site's index.fcgi, the script Apache starts for FastCGI. It is made once
  # by rake v7cms:setup from the gem's template; this brings an existing one up
  # to date (rake v7cms:fcgi) without losing the absolute Ruby path that was put
  # in its first line on the server.
  class EntryScript
    MARKER = /^# v7cms-entry-script: (\d+)\s*$/
    TEMPLATE = File.expand_path('../templates/index.fcgi', __dir__)

    # The entry script number in a script's text, or nil.
    def self.number(text)
      text.to_s[MARKER, 1]&.to_i
    end

    def initialize(project_root:, template: TEMPLATE)
      @path = File.join(project_root, 'index.fcgi')
      @template = template
    end

    attr_reader :path

    # True when the file exists and its number is older than the template's.
    def outdated?
      return false unless File.exist?(path)

      (self.class.number(File.read(path)) || 0) < (self.class.number(template_text) || 0)
    end

    # Writes the file when it differs; returns the line to print.
    def refresh
      existing = File.exist?(path) ? File.read(path) : nil
      content = content_for(existing)
      return "#{path} is already current (entry script #{self.class.number(content)})" if existing == content

      write_atomically(content)
      if existing
        "Updated #{path} (entry script #{self.class.number(existing) || 'none'} -> #{self.class.number(content)})"
      else
        "Created #{path} (entry script #{self.class.number(content)})"
      end
    end

    private

    def template_text
      File.read(@template)
    end

    # The template, with the existing file's first line when that is a shebang.
    def content_for(existing)
      text = template_text
      first = existing&.lines&.first.to_s
      return text unless first.start_with?('#!')

      text.sub(/\A[^\n]*\n?/) { "#{first.chomp}\n" }
    end

    def write_atomically(content)
      temp = File.join(File.dirname(path), ".index.fcgi.#{Process.pid}.tmp")
      File.write(temp, content)
      File.chmod(0o755, temp)
      File.rename(temp, path)
    ensure
      FileUtils.rm_f(temp) if temp && File.exist?(temp)
    end
  end
end
