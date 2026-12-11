# frozen_string_literal: true

require 'fileutils'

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

        temp = "#{target}.tmp-#{Process.pid}"
        File.write(temp, body)
        File.rename(temp, target)
        true
      ensure
        FileUtils.rm_f(temp) if temp && File.exist?(temp)
      end

      def delete(relative_path) # rubocop:disable Naming/PredicateMethod
        target = resolve!(relative_path)
        FileUtils.rm_f(target)
        prune_empty_directories(File.dirname(target))
        true
      end

      def resolve!(relative_path)
        root = File.expand_path(StaticSite.root)
        target = File.expand_path(relative_path, root)
        raise UnsafePath, "#{relative_path} is outside #{root}" unless target.start_with?(root + File::SEPARATOR)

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
