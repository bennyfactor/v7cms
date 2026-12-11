# frozen_string_literal: true

require 'logger'

module V7CMS
  # Builds the public site as files under public/ by rendering paths through
  # the application. See docs/ARCHITECTURE.md.
  module StaticSite
    # Answers that mean the path no longer has a page of its own: not found,
    # gone, or moved by a Redirect record.
    GONE_STATUSES = [301, 302, 307, 308, 404, 410].freeze

    class << self
      attr_writer :root, :logger

      def root
        @root ||= File.join(V7CMS.project_root, 'public')
      end

      def logger
        @logger ||= Logger.new($stdout)
      end

      # Builds each path: writes the file when the app answers 200, removes it
      # when the app answers 404, 410 or with a redirect (the post is gone or
      # moved), and records anything else as a failure, leaving the existing
      # file alone. Never raises. The cached Setting is dropped first, because
      # another process may have changed it or this one may hold unsaved values.
      def build(paths)
        V7CMS::Setting.clear_cache!
        result = { built: [], removed: [], failed: [] }
        paths.uniq.each { |path| build_one(path, result) }
        result
      end

      # Builds every manifest path, then removes owned files that belong to no
      # path. Only files that existed when the build started are candidates,
      # and a candidate is kept when it is listed by a manifest read fresh just
      # before pruning (so a post published during the build survives) or when
      # its mtime is at or after the build start (so a replacement written by
      # anyone during the build survives). Not guaranteed: a publish that lands
      # between the fresh manifest read and the delete of its stale file can
      # still lose the file, and a clock step or a coarse filesystem mtime can
      # misjudge a write made within the same timestamp tick as the start. A
      # page unpublished during a full build is cleaned up by its own change
      # event. Failures of a single path or file are recorded in the result;
      # errors reading the manifest or the directory propagate (the queue's
      # flush rescues them, the rake task shows them).
      def build_all
        V7CMS::Setting.clear_cache!
        started_at = Time.now
        existing = owned_files
        result = build(Manifest.paths)
        expected = Manifest.paths.filter_map { |path| Manifest.file_for(path) }.to_set
        existing.each do |relative|
          prune(relative, result) unless expected.include?(relative) || rewritten_since?(relative, started_at)
        end
        result
      end

      # Called from model commit hooks. See ChangeMap for what gets rebuilt.
      def changed(record)
        return if state[:building]

        paths = ChangeMap.paths_for(record)
        if paths == :all
          state[:all] = true
        else
          state[:paths].concat(paths)
        end
        flush if state[:depth].zero?
      rescue StandardError => e
        logger.error("Static change tracking failed for #{record.class}: #{e.class}: #{e.message}")
      end

      # fresh: true is passed by the web app, where requests never nest, so a
      # depth left over from a request that died cannot block future builds.
      # Use it only at the web edge: inside a deferring block it resets the
      # outer depth and causes an early flush.
      def begin_request(fresh: false)
        state[:depth] = 0 if fresh
        state[:depth] += 1
      end

      def end_request
        state[:depth] -= 1 if state[:depth].positive?
        flush if state[:depth].zero?
      end

      # Queues changes made inside the block and builds once at the end, so a
      # request that commits many records rebuilds the site a single time.
      def deferring
        begin_request
        yield
      ensure
        end_request
      end

      # Builds what is queued (everything if any change was site-wide), clears
      # the queue, and returns the build result, or nil if nothing was queued.
      # Does nothing while a build is already running on this thread, so a
      # nested flush can neither take the queue nor clear the building flag.
      # The queue cannot grow during a build, because changed ignores changes
      # while building; nothing is dequeued behind a running build.
      def flush
        return nil if state[:building]

        all = state[:all]
        paths = state[:paths].uniq
        state[:all] = false
        state[:paths] = []
        return nil unless all || paths.any?

        run_build(all, paths)
      end

      private

      # Only the invocation that sets the flag resets it.
      def run_build(all, paths)
        state[:building] = true
        begin
          all ? build_all : build(paths)
        rescue StandardError => e
          logger.error("Static build failed: #{e.class}: #{e.message}")
          nil
        ensure
          state[:building] = false
        end
      end

      def state
        Thread.current[:v7cms_static_site] ||= { depth: 0, all: false, paths: [], building: false }
      end

      def build_one(path, result)
        relative = Manifest.file_for(path)
        return unless relative

        response = Renderer.render(path)
        if response.ok?
          Writer.write(relative, response.body)
          result[:built] << path
        elsif GONE_STATUSES.include?(response.status)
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

      def rewritten_since?(relative, started_at)
        File.mtime(File.join(root, relative)) >= started_at
      rescue Errno::ENOENT
        true # already gone, nothing to prune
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
