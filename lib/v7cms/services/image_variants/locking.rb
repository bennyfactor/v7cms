# frozen_string_literal: true

require 'digest'
require 'fileutils'

module V7CMS
  class ImageVariants
    # Per-storage-key locks for remaking sized copies, shared by every process
    # (flock on files under _sized/.locks). Extended onto ImageVariants' singleton.
    module Locking
      # Runs the block holding an exclusive lock for this storage key, shared by
      # every process that remakes its square copy (flock on a file under
      # _sized/.locks). If the lock file cannot be opened it logs and runs the
      # block without the lock rather than failing the request.
      def with_square_lock(storage_key)
        entered = false
        begin
          path = lock_path(storage_key)
          FileUtils.mkdir_p(File.dirname(path))
          File.open(path, File::RDWR | File::CREAT) do |file|
            file.flock(File::LOCK_EX) # closing the descriptor releases it
            entered = true
            return yield
          end
        rescue SystemCallError => e
          raise if entered

          warn "ImageVariants lock unavailable for #{storage_key}, going without it: #{e.message}"
        end
        yield
      end

      def lock_path(storage_key)
        File.join(base_path, DIR, LOCK_DIR, "#{Digest::SHA256.hexdigest(storage_key.to_s)}.lock")
      end
    end
  end
end
