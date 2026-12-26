# frozen_string_literal: true

require 'fileutils'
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
      # file alone. Never raises. The whole build runs under the build lock
      # (see with_build_lock), so it cannot write a page it rendered before
      # another build removed that page. The cached Setting is dropped first,
      # because another process may have changed it or this one may hold
      # unsaved values.
      def build(paths)
        with_build_lock do
          V7CMS::Setting.clear_cache!
          result = { built: [], removed: [], failed: [] }
          paths.uniq.each { |path| build_one(path, result) }
          result
        end
      end

      # Builds every manifest path, then removes owned files that belong to no
      # path. The whole build runs under the build lock, so other builds
      # (this gem version) cannot interleave with it. Only files that existed
      # when the build started are candidates. A candidate is deleted only
      # when both hold: a manifest read fresh just before pruning does not
      # list it, and its file identity (inode, mtime and size) is still the
      # one recorded at the start. The lock does not cover writers that do not
      # take it: a process still running an older gem version during a rolling
      # deploy, or a file placed by hand. The fresh manifest read keeps a post
      # that such a process published during the build, and the identity
      # check keeps a file it (or anyone) replaced. Every write goes to a
      # temporary file that is renamed into place, so a rewritten file always
      # has a new inode; no clock is compared. Not guaranteed against those
      # unlocked writers: a publish or rewrite that lands between the check
      # and the delete can still lose the file. A page unpublished during a
      # full build is cleaned up by its own change event. Failures of a single path or file are recorded in
      # the result; errors reading the manifest or the directory propagate
      # (the queue's flush rescues them, the rake task shows them).
      def build_all
        with_build_lock do
          V7CMS::Setting.clear_cache!
          snapshot = owned_files.to_h { |relative| [relative, identity(relative)] }
          result = build(Manifest.paths)
          expected = Manifest.paths.filter_map { |path| Manifest.file_for(path) }.to_set
          snapshot.each do |relative, before|
            next if expected.include?(relative)

            now = identity(relative)
            prune(relative, result) if now && now == before
          end
          result
        end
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

      # Queues a rebuild of every built file, for a change that is not a record
      # change ChangeMap knows about (a deleted upload that built pages still
      # refer to). Like changed, it builds at once outside a deferring block and
      # is ignored while a build runs.
      def request_full_rebuild
        return if state[:building]

        state[:all] = true
        flush if state[:depth].zero?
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

      # Serialises builds across processes and threads with an exclusive flock
      # on <root>/.static-build.lock, held for the whole render-and-write.
      # Because each build renders inside its critical section, it can never
      # write a response that predates another build's removal. The lock file
      # is a dotfile (the generated .htaccess blocks those) and is outside
      # Manifest::OWNED_GLOBS, so the prune ignores it.
      #
      # Re-entrant on one thread: a build can start another (a render that
      # commits a tracked record during a rake build_all), and a second flock
      # on a new descriptor would deadlock, so only depth 0 takes the OS lock.
      #
      # Never raises: if the lock cannot be opened or taken (read-only
      # directory, filesystem without flock), it logs an error and builds
      # without the lock rather than skipping the build or failing the
      # model callback or admin request that triggered it.
      def with_build_lock(&)
        return nested_build(&) if state[:lock_depth].positive?

        entered = false
        begin
          FileUtils.mkdir_p(root)
          File.open(File.join(root, '.static-build.lock'), File::RDWR | File::CREAT) do |file|
            file.flock(File::LOCK_EX) # closing the descriptor releases the lock
            entered = true
            return nested_build(&)
          end
        rescue StandardError => e
          raise if entered # the build's own error, not a lock failure

          logger.error("Static build lock unavailable, building without it: #{e.class}: #{e.message}")
        end
        nested_build(&)
      end

      # Marks the build as running so changes made by its own renders (a
      # Setting or Theme row created on an empty database) are ignored, then
      # restores the previous value: run_build and flush own the outermost flag.
      def nested_build
        state[:lock_depth] += 1
        was_building = state[:building]
        state[:building] = true
        yield
      ensure
        state[:building] = was_building
        state[:lock_depth] -= 1
      end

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
        Thread.current[:v7cms_static_site] ||= { depth: 0, all: false, paths: [], building: false, lock_depth: 0 }
      end

      def build_one(path, result)
        relative = Manifest.file_for(path)
        return unless relative

        return remove_unbuildable(path, relative, result) unless Manifest.buildable?(path)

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

      # The feeds and the sitemap need the Site URL. Without it nothing is
      # written and any earlier file is removed, whatever the app would answer.
      def remove_unbuildable(path, relative, result)
        Writer.delete(relative)
        result[:removed] << path
      end

      def prune(relative, result)
        Writer.delete(relative)
        result[:removed] << relative
      rescue StandardError => e
        logger.error("Static prune failed for #{relative}: #{e.class}: #{e.message}")
        result[:failed] << relative
      end

      # What identifies a file's current contents; nil if it is gone.
      def identity(relative)
        stat = File.stat(File.join(root, relative))
        [stat.ino, stat.mtime, stat.size]
      rescue Errno::ENOENT
        nil
      end

      def owned_files
        Manifest::OWNED_GLOBS.flat_map { |glob| Dir.glob(glob, base: root) }.select { |relative| File.file?(File.join(root, relative)) }
      end
    end
  end
end

require_relative 'static_site/writer'
require_relative 'static_site/renderer'
require_relative 'static_site/manifest'
require_relative 'static_site/change_map'
