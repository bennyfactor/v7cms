# frozen_string_literal: true

require 'fileutils'
require 'securerandom'

module V7CMS
  # The site's index.fcgi, the script Apache starts for FastCGI. It is made once
  # by rake v7cms:setup from the gem's template; this brings an existing one up
  # to date (rake v7cms:fcgi) without losing the absolute Ruby path that was put
  # in its first line on the server.
  class EntryScript
    # Raised for a file this class will not touch.
    class Error < StandardError; end

    MARKER = /^# v7cms-entry-script: (\d+)\s*$/
    TEMPLATE = File.expand_path('../templates/index.fcgi', __dir__)
    BOM = "\xEF\xBB\xBF".b.freeze
    # The copy of the file that a refresh replaces. The ".bak" ending is one the
    # .htaccess rules already refuse to serve (a copy ending in ".previous"
    # would not be, and Apache would take the ".fcgi" in its name as a handler).
    BACKUP_NAME = 'index.fcgi.bak'
    # How many random names are tried for the temporary file.
    TEMP_ATTEMPTS = 10

    # The entry script number in a script's text, or nil.
    def self.number(text)
      text.to_s[MARKER, 1]&.to_i
    end

    def initialize(project_root:, template: TEMPLATE)
      @path = File.join(project_root, 'index.fcgi')
      @template = template
    end

    attr_reader :path

    def backup_path
      File.join(File.dirname(path), BACKUP_NAME)
    end

    # True when the file exists and its number is older than the template's.
    def outdated?
      return false unless File.exist?(path)

      (self.class.number(read_existing) || 0) < (self.class.number(template_text) || 0)
    end

    # Writes the file when it differs; returns the lines to print.
    def refresh
      refuse_symbolic_link
      raw = File.exist?(path) ? File.binread(path) : nil
      existing = raw && text_of(raw)
      content = content_for(existing)
      return already_current(content) if raw == content.b

      lines = [summary(existing, content)]
      write_atomically(content) { lines << saved_copy(raw) if raw }
      lines.join("\n")
    end

    private

    def refuse_symbolic_link
      return unless File.symlink?(path)

      raise Error, "#{path} is a symbolic link (to #{File.readlink(path)}). v7cms will not replace a link: " \
                   'update the file it points to yourself, or replace the link with a regular file. Nothing was changed.'
    end

    def already_current(content)
      line = "#{path} is already current (entry script #{self.class.number(content)})"
      mode = File.stat(path).mode & 0o777
      return line if mode == 0o755

      File.chmod(0o755, path)
      "#{line}; its mode was #{format('%04o', mode)}, now 0755"
    end

    def summary(existing, content)
      if existing
        "Updated #{path} (entry script #{marker_in(existing) || 'none'} -> #{self.class.number(content)})"
      else
        "Created #{path} (entry script #{self.class.number(content)})"
      end
    end

    # Keeps the file being replaced, as a plain file that cannot be executed and
    # that nobody can read who could not read the original: its permission bits
    # without the execute bits. It is created with those bits and never replaces
    # or follows an entry that appears at the name after the old copy is removed.
    def saved_copy(raw)
      mode = File.stat(path).mode & 0o666
      FileUtils.rm_f(backup_path) # not through a link that may stand there
      File.open(backup_path, File::WRONLY | File::CREAT | File::EXCL, mode) do |file|
        file.chmod(mode) # the umask may have cleared bits at creation
        file.write(raw)
      end
      "The old file was saved as #{backup_path} (mode #{format('%04o', mode)}; delete it when you no longer need it)"
    end

    # The file's text without a byte order mark, or nil when it is not valid
    # UTF-8: such a file is read as binary and has no marker.
    def text_of(raw)
      raw = raw.byteslice(BOM.bytesize..) if raw.start_with?(BOM)
      text = raw.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text : raw.b
    end

    # The entry script number, nil for a file that is not valid UTF-8.
    def marker_in(text)
      self.class.number(text) if text.encoding == Encoding::UTF_8
    end

    def read_existing
      text = text_of(File.binread(path))
      text.encoding == Encoding::UTF_8 ? text : ''
    end

    def template_text
      File.read(@template)
    end

    # The template, with the existing file's first line when that is a shebang.
    def content_for(existing)
      text = template_text
      first = existing&.lines&.first.to_s.dup.force_encoding(Encoding::UTF_8)
      return text unless first.valid_encoding? && first.start_with?('#!')

      text.sub(/\A[^\n]*\n?/) { "#{first.chomp}\n" }
    end

    # Writes the content to a new temporary file beside the target, yields (so
    # the old file can be kept first), and renames the temporary file over it.
    # Only a file this call created is ever removed.
    def write_atomically(content)
      temp = create_temp(content)
      yield
      File.rename(temp, path)
    ensure
      FileUtils.rm_f(temp) if temp
    end

    # A new file with an unpredictable name, created with O_EXCL so that nothing
    # already standing at the name (a symbolic link included) is followed or
    # replaced; such a name is skipped. Returns its path, written and mode 0755.
    def create_temp(content)
      TEMP_ATTEMPTS.times do
        name = File.join(File.dirname(path), ".index.fcgi.#{SecureRandom.hex(16)}.tmp")
        file = begin
          File.open(name, File::WRONLY | File::CREAT | File::EXCL, 0o755)
        rescue Errno::EEXIST
          next
        end
        return fill_temp(file, name, content)
      end
      raise Error, "could not create a temporary file in #{File.dirname(path)}. Nothing was changed."
    end

    def fill_temp(file, name, content)
      file.chmod(0o755) # the umask may have cleared bits at creation
      file.write(content)
      file.close
      name
    rescue Exception # rubocop:disable Lint/RescueException
      file.close unless file.closed?
      FileUtils.rm_f(name)
      raise
    end
  end
end
