# frozen_string_literal: true

require 'logger'

module V7CMS
  # Builds the public site as files under public/ by rendering paths through
  # the application. See docs/ARCHITECTURE.md.
  module StaticSite
    class << self
      attr_writer :root, :logger

      def root
        @root ||= File.join(V7CMS.project_root, 'public')
      end

      def logger
        @logger ||= Logger.new($stdout)
      end

      # Builds each path: writes the file when the app answers 200, removes it
      # when the app answers 404, and records anything else as a failure,
      # leaving the existing file alone. Never raises.
      def build(paths)
        result = { built: [], removed: [], failed: [] }
        paths.uniq.each { |path| build_one(path, result) }
        result
      end

      def build_all
        paths = Manifest.paths
        result = build(paths)
        expected = paths.filter_map { |path| Manifest.file_for(path) }
        owned_files.each do |relative|
          next if expected.include?(relative)

          Writer.delete(relative)
          result[:removed] << relative
        end
        result
      end

      private

      def build_one(path, result)
        relative = Manifest.file_for(path)
        return unless relative

        response = Renderer.render(path)
        if response.ok?
          Writer.write(relative, response.body)
          result[:built] << path
        elsif response.status == 404
          Writer.delete(relative)
          result[:removed] << path
        else
          raise "unexpected status #{response.status}"
        end
      rescue StandardError => e
        logger.error("Static build failed for #{path}: #{e.class}: #{e.message}")
        result[:failed] << path
      end

      def owned_files
        Manifest::OWNED_GLOBS.flat_map do |glob|
          Dir.glob(File.join(root, glob)).map { |file| file.delete_prefix("#{root}/") }
        end
      end
    end
  end
end

require_relative 'static_site/writer'
require_relative 'static_site/renderer'
require_relative 'static_site/manifest'
