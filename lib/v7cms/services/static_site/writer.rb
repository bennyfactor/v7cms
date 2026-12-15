# frozen_string_literal: true

require 'fileutils'
require 'securerandom'

module V7CMS
  module StaticSite
    # Writes and deletes built files. Every path is checked to be inside
    # StaticSite.root with no symlinked component, because slugs come from
    # user input.
    module Writer
      class UnsafePath < StandardError; end

      module_function

      def write(relative_path, body)
        target = resolve!(relative_path)
        FileUtils.mkdir_p(File.dirname(target))
        resolve!(relative_path) # re-check now that the directories exist

        temp = "#{target}.tmp-#{SecureRandom.hex(8)}"
        # EXCL: never follow a symlink or reuse a file already at this path.
        created = false
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL) do |file|
          created = true
          file.write(body)
        end
        File.rename(temp, target)
        true
      ensure
        FileUtils.rm_f(temp) if created && File.exist?(temp)
      end

      def delete(relative_path) # rubocop:disable Naming/PredicateMethod
        target = resolve!(relative_path)
        begin
          File.delete(target)
        rescue Errno::ENOENT
          # already gone: the goal state
        end
        prune_empty_directories(File.dirname(target))
        true
      end

      def resolve!(relative_path)
        raise UnsafePath, 'path contains a NUL byte' if relative_path.to_s.include?("\0")

        root = File.expand_path(StaticSite.root)
        target = File.expand_path(relative_path, root)
        raise UnsafePath, "#{relative_path} is outside #{root}" unless target.start_with?(root + File::SEPARATOR)

        owned = (relative_path.to_s == Manifest::ROOT_FILE && target == File.join(root, Manifest::ROOT_FILE)) ||
                Manifest::OWNED_DIRS.any? { |dir| target.start_with?(File.join(root, dir) + File::SEPARATOR) }
        raise UnsafePath, "#{relative_path} is not #{Manifest::ROOT_FILE} or under #{Manifest::OWNED_DIRS.join(' or ')}" unless owned

        check = target
        while check != root
          raise UnsafePath, "#{relative_path} passes through a symlink" if File.symlink?(check)

          check = File.dirname(check)
        end
        target
      end

      def prune_empty_directories(dir)
        root = File.expand_path(StaticSite.root)
        while dir.start_with?(root + File::SEPARATOR) && File.dirname(dir) != root
          break unless Dir.exist?(dir) && Dir.empty?(dir)

          Dir.rmdir(dir)
          dir = File.dirname(dir)
        end
      end
    end
  end
end
