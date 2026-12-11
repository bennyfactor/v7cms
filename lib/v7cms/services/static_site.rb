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

      # Builds every manifest path, then removes owned files that belong to no
      # path. Only files that existed when the build started are considered for
      # removal. Remaining limitation: a page published during a full build
      # keeps its file (it is never pruned), and a page unpublished during a
      # full build is cleaned up by its own change event. Never raises.
      def build_all
        existing = owned_files
        paths = Manifest.paths
        result = build(paths)
        expected = paths.filter_map { |path| Manifest.file_for(path) }.to_set
        existing.each { |relative| prune(relative, result) unless expected.include?(relative) }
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

      def prune(relative, result)
        Writer.delete(relative)
        result[:removed] << relative
      rescue StandardError => e
        logger.error("Static prune failed for #{relative}: #{e.class}: #{e.message}")
        result[:failed] << relative
      end

      def owned_files
        Manifest::OWNED_GLOBS.flat_map { |glob| Dir.glob(glob, base: root) }
      end
    end
  end
end

require_relative 'static_site/writer'
require_relative 'static_site/renderer'
require_relative 'static_site/manifest'
require_relative 'static_site/change_map'
