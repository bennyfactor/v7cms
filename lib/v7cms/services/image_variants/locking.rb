# frozen_string_literal: true

require 'digest'
require 'fileutils'

module V7CMS
  class ImageVariants
    # Per-storage-key locks shared by every process (flock on files under
    # _sized/.locks). Extended onto ImageVariants' singleton.
    #
    # Every operation that writes or removes copies for a key (generate, the
    # square remake, the backfill, delete) runs inside with_key_lock, so they
    # take turns. Lock files are never removed, not by delete and not by the
    # temp-file sweep: a lock file that is deleted while someone holds it lets
    # the next caller lock a new file and run beside the holder. They are empty
    # files named by a hash of the key, so leaving them is cheap.
    module Locking
      # Runs the block holding an exclusive lock for this storage key. A second
      # use of the same key on the same thread (generate called from inside
      # delete's block, say) runs inside the lock already held: flock on a
      # second descriptor in one process would block on itself. If the lock file
      # cannot be opened it logs and runs the block without the lock rather
      # than failing the request.
      def with_key_lock(storage_key)
        held = (Thread.current[:v7cms_image_locks] ||= [])
        return yield if held.include?(storage_key)

        entered = false
        begin
          locked(storage_key, held) do
            entered = true
            yield
          end
        rescue SystemCallError => e
          raise if entered

          warn "ImageVariants lock unavailable for #{storage_key}, going without it: #{e.message}"
          yield
        end
      end

      def lock_path(storage_key)
        File.join(base_path, DIR, LOCK_DIR, "#{Digest::SHA256.hexdigest(storage_key.to_s)}.lock")
      end

      private

      def locked(storage_key, held)
        path = lock_path(storage_key)
        FileUtils.mkdir_p(File.dirname(path))
        File.open(path, File::RDWR | File::CREAT) do |file|
          file.flock(File::LOCK_EX) # closing the descriptor releases it
          held.push(storage_key)
          begin
            return yield
          ensure
            held.delete(storage_key)
          end
        end
      end
    end
  end
end
