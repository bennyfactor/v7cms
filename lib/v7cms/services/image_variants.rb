# frozen_string_literal: true

require 'fastimage'
require 'digest'
require 'fileutils'
require 'securerandom'
require_relative 'image_variants/locking'
require_relative 'image_variants/conversion'

module V7CMS
  # Pre-made sized copies of uploaded raster images. Copies live only under
  # <upload>/_sized/<size>/<storage_key>, never beside an original, so Apache
  # serves them as plain files. ImageMagick is optional: without it nothing is
  # generated and everything else keeps working.
  class ImageVariants
    DIR = '_sized'
    WIDTHS = { 'w480' => 480, 'w960' => 960, 'w1280' => 1280 }.freeze
    SQUARE = { 'sq320' => 320 }.freeze
    CONTENT_TYPES = %w[image/jpeg image/png image/webp].freeze
    QUALITY = 82
    # Quality applies to lossy formats only; PNG output is left at its defaults.
    QUALITY_TYPES = %w[.jpg .jpeg .webp].freeze
    # ImageMagick picks a decoder from the file's magic bytes unless told which
    # coder to use; naming it makes a file of another kind fail instead.
    CODERS = { 'image/jpeg' => 'jpeg', 'image/png' => 'png', 'image/webp' => 'webp' }.freeze
    # Temporary files left by an interrupted run are swept once they are this old.
    TEMP_MAX_AGE = 3600
    # Lock files live here, under _sized. The name starts with a dot, so the
    # upload route never serves it and the asset import never lists it.
    LOCK_DIR = '.locks'

    # Raised inside a locked write when the original has gone, so nothing is
    # published and the copies are cleared.
    class OriginalGone < StandardError; end

    class << self
      include Locking
      include Conversion

      def available?
        return @available if defined?(@available)

        @available = begin
          require 'image_processing/mini_magick'
          MiniMagick.cli_version
          true
        rescue LoadError, MiniMagick::Error, Errno::ENOENT
          false
        end
      end

      def eligible?(content_type)
        CONTENT_TYPES.include?(content_type.to_s)
      end

      def sizes
        WIDTHS.keys + SQUARE.keys
      end

      def key_for(size, storage_key)
        "#{DIR}/#{size}/#{storage_key}"
      end

      def url_for(size, storage_key)
        "/upload/#{key_for(size, storage_key)}"
      end

      # The size an image is displayed at, as [width, height], or nil when it
      # cannot be read. Every size decision and every stored width/height goes
      # through here so a photo stored landscape with an EXIF rotation counts as
      # portrait. FastImage (2.x) already reports JPEG sizes with width and
      # height swapped for EXIF orientations 5 to 8, so it is not swapped again.
      def dimensions(path)
        size = FastImage.size(path)
        size&.map(&:to_i)
      rescue StandardError
        nil
      end

      # Makes every applicable copy that does not exist yet (all of them when
      # force) and returns the size names now present on disk. Returns [] when
      # ImageMagick is missing, the type is ineligible, or the file cannot be
      # read; a size that fails is skipped and the others are still made. The
      # decision is made from the file itself.
      # focal is [x, y] as fractions of the displayed width and height, or nil
      # for a centre crop; it only affects the square copy.
      # Runs under the key's lock, like every writer, and the square is cropped
      # for the point stored for the key when it is made; focal is used only
      # when no asset row exists.
      def generate(storage_key, content_type:, force: false, focal: nil)
        return [] unless copyable?(storage_key, content_type)

        with_key_lock(storage_key) do
          make_copies(storage_key, content_type, force: force, focal: focal, only: nil)[:present]
        end
      end

      # Remakes just the square copy, cropped around the asset's focal point
      # (nil: the centre). Remakes for one key run one at a time, across
      # processes, and the point is read again from the database once the lock
      # is held, so the square always matches what is stored; focal is used only
      # when no asset row exists for the key. While the new copy is being written
      # the old one stays in place, but if it cannot be made the old one is
      # removed, because it shows a crop that no longer matches the stored point
      # (the admin then falls back to the original, and saving the point again
      # makes the square). That holds without ImageMagick too: the stale square
      # goes. Returns the size names now present.
      def remake_square(storage_key, content_type:, focal: nil)
        return [] unless eligible?(content_type) && safe_key?(storage_key)

        square = SQUARE.keys.first
        with_key_lock(storage_key) do
          made = available? && make_copies(storage_key, content_type, force: true, focal: focal, only: SQUARE.keys)
          remove_copy(square, storage_key) unless made && made[:written].include?(square)
          existing(storage_key).keys
        end
      end

      def existing(storage_key)
        return {} unless safe_key?(storage_key)

        sizes.each_with_object({}) do |size, found|
          found[size] = url_for(size, storage_key) if File.file?(path_for(key_for(size, storage_key)))
        end
      end

      # Removes every copy for the key. The block, if given, runs first under
      # the same lock (the asset route removes the original there), so a writer
      # that was waiting finds the original gone and writes nothing. The lock
      # file stays: see Locking.
      def delete(storage_key)
        return yield if block_given? && !safe_key?(storage_key)
        return unless safe_key?(storage_key)

        with_key_lock(storage_key) do
          yield if block_given?
          sizes.each { |size| remove_copy(size, storage_key) }
        end
        nil
      end

      # Removes temporary files an interrupted run left under _sized (names
      # starting with a dot and containing ".tmp.") that are older than
      # max_age seconds. Returns how many were removed.
      def sweep_temp_files(max_age: TEMP_MAX_AGE)
        root = File.join(base_path, DIR)
        return 0 unless Dir.exist?(root)

        cutoff = Time.now - max_age
        locks = File.join(root, LOCK_DIR, '')
        Dir.glob(File.join(root, '**', '.*.tmp.*'), File::FNM_DOTMATCH).count do |path|
          next false if path.start_with?(locks)
          next false unless File.file?(path) && File.mtime(path) < cutoff

          FileUtils.rm_f(path)
          true
        end
      end

      # Makes missing copies (all of them when force) for every image asset.
      # Returns counts. Removes the old query-resize cache if present. Yields
      # (assets done, total assets) after each asset when given a block.
      def backfill(force: false)
        counts = { looked_at: 0, made: 0, skipped: 0, failed: 0 }
        images = V7CMS::Asset.images
        total = images.count
        images.find_each do |asset|
          counts[:looked_at] += 1
          outcome, made = backfill_asset(asset, force)
          counts[outcome] += 1 if outcome != :made
          counts[:made] += made
          yield counts[:looked_at], total if block_given?
        end
        FileUtils.rm_rf(File.join(base_path, '.cache'))
        counts
      end

      private

      # Directories are shared between images, so another process may empty,
      # fill or remove one while this runs. Losing that race is harmless.
      def prune_empty_dirs(dir, root)
        while dir.start_with?("#{root}/") && Dir.exist?(dir) && Dir.empty?(dir)
          Dir.rmdir(dir)
          dir = File.dirname(dir)
        end
      rescue SystemCallError
        nil
      end

      def remove_copy(size, storage_key)
        path = path_for(key_for(size, storage_key))
        FileUtils.rm_f(path)
        prune_empty_dirs(File.dirname(path), File.join(base_path, DIR))
      end

      # The focal point stored for the key right now, else the one given.
      def stored_focal(storage_key, given)
        record = V7CMS::Asset.focal_point_columns? && V7CMS::Asset.find_by(storage_key: storage_key)
        record ? record.focal : given
      end

      # { present: sizes on disk afterwards, written: sizes written by this
      # call, failed: sizes this call tried and could not write }. A forced
      # rewrite that fails keeps the old file, so present alone cannot say what
      # this call did.
      def make_copies(storage_key, content_type, force:, focal:, only:)
        return empty_result unless copyable?(storage_key, content_type)

        source = path_for(storage_key)
        return clear_copies(storage_key) unless File.file?(source)

        displayed = dimensions(source)
        return empty_result unless displayed

        sizes = wanted(*displayed).select { |size| !only || only.include?(size) }
        result = copy_sizes(sizes, storage_key, { source: source, displayed: displayed, content_type: content_type }, force, focal)
        result.merge(present: existing(storage_key).keys)
      rescue OriginalGone
        clear_copies(storage_key)
      rescue StandardError => e
        warn "ImageVariants error for #{storage_key}: #{e.message}"
        empty_result
      end

      def empty_result
        { present: [], written: [], failed: [] }
      end

      def copy_sizes(sizes, storage_key, image, force, focal)
        result = empty_result
        sizes.each do |size|
          dest = path_for(key_for(size, storage_key))
          next if !force && File.file?(dest)

          # Read again at the moment of the crop: a point saved meanwhile wins.
          point = SQUARE.key?(size) ? stored_focal(storage_key, focal) : nil
          ok = make_copy(image[:source], dest, size, point, image.slice(:displayed, :content_type))
          (ok ? result[:written] : result[:failed]) << size
        end
        result
      end

      # The original is gone: no copy may stay reachable.
      def clear_copies(storage_key)
        sizes.each { |size| remove_copy(size, storage_key) }
        empty_result
      end

      def copyable?(storage_key, content_type)
        available? && eligible?(content_type) && safe_key?(storage_key)
      end

      # One size failing is reported and must not stop the others. Returns
      # whether the copy was written.
      def make_copy(source, dest, size, focal, image)
        write_copy(source, dest, size, focal, image)
        true
      rescue OriginalGone
        raise
      rescue StandardError => e
        raise OriginalGone unless File.file?(source)

        warn "ImageVariants error for #{dest.delete_prefix(base_path)} (#{size}): #{e.message}"
        false
      end

      # Returns [:made | :skipped | :failed, copies newly made].
      def backfill_asset(asset, force)
        return [:skipped, 0] unless eligible?(asset.content_type)

        width, height = dimensions(path_for(asset.storage_key))
        return [:failed, 0] unless width && height

        asset.update_columns(width: width, height: height) if [asset.width, asset.height] != [width, height]
        result = with_key_lock(asset.storage_key) do
          make_copies(asset.storage_key, asset.content_type, force: force, focal: asset.focal, only: nil)
        end
        failed = result[:failed].any? || result[:present].size < wanted(width, height).size
        [failed ? :failed : :made, result[:written].size]
      end

      def wanted(width, height)
        sizes = WIDTHS.select { |_, w| width > w }.keys
        sizes += SQUARE.select { |_, s| width >= s && height >= s }.keys
        sizes
      end

      def safe_key?(storage_key)
        key = storage_key.to_s
        !key.empty? && !key.start_with?('/', "#{DIR}/", '.cache/') && key.split('/').none?('..')
      end

      def base_path
        V7CMS::Asset.storage_adapter.base_path
      end

      def path_for(key)
        File.join(base_path, key)
      end
    end
  end
end
