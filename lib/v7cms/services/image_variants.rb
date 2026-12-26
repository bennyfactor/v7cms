# frozen_string_literal: true

require 'fastimage'
require 'digest'
require 'fileutils'
require 'securerandom'
require_relative 'image_variants/locking'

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

    class << self
      include Locking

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
      def generate(storage_key, content_type:, force: false, focal: nil)
        make_copies(storage_key, content_type, force: force, focal: focal, only: nil)[:present]
      end

      # Remakes just the square copy, cropped around the asset's focal point
      # (nil: the centre). Remakes for one key run one at a time, across
      # processes, and the point is read again from the database once the lock
      # is held, so the square always matches what is stored; focal is used only
      # when no asset row exists for the key. While the new copy is being written
      # the old one stays in place, but if it cannot be made the old one is
      # removed, because it shows a crop that no longer matches the stored point
      # (the admin then falls back to the original, and saving the point again
      # makes the square). Returns the size names now present.
      def remake_square(storage_key, content_type:, focal: nil)
        square = SQUARE.keys.first
        with_square_lock(storage_key) do
          result = make_copies(storage_key, content_type, force: true, focal: stored_focal(storage_key, focal),
                                                          only: SQUARE.keys)
          remove_copy(square, storage_key) unless result[:written].include?(square)
          existing(storage_key).keys
        end
      end

      def existing(storage_key)
        return {} unless safe_key?(storage_key)

        sizes.each_with_object({}) do |size, found|
          found[size] = url_for(size, storage_key) if File.file?(path_for(key_for(size, storage_key)))
        end
      end

      def delete(storage_key)
        return unless safe_key?(storage_key)

        sizes.each { |size| remove_copy(size, storage_key) }
        FileUtils.rm_f(lock_path(storage_key))
        prune_empty_dirs(File.join(base_path, DIR, LOCK_DIR), File.join(base_path, DIR))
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

      def prune_empty_dirs(dir, root)
        while dir.start_with?("#{root}/") && Dir.exist?(dir) && Dir.empty?(dir)
          Dir.rmdir(dir)
          dir = File.dirname(dir)
        end
      end

      def remove_copy(size, storage_key)
        path = path_for(key_for(size, storage_key))
        FileUtils.rm_f(path)
        prune_empty_dirs(File.dirname(path), File.join(base_path, DIR))
      end

      def stored_focal(storage_key, given)
        record = V7CMS::Asset.focal_point_columns? && V7CMS::Asset.find_by(storage_key: storage_key)
        record ? record.focal : given
      end

      # { present: sizes on disk afterwards, written: sizes written by this
      # call, failed: sizes this call tried and could not write }. A forced
      # rewrite that fails keeps the old file, so present alone cannot say what
      # this call did.
      def make_copies(storage_key, content_type, force:, focal:, only:)
        result = { present: [], written: [], failed: [] }
        source = path_for(storage_key)
        displayed = copyable?(storage_key, content_type) && File.file?(source) && dimensions(source)
        return result unless displayed

        wanted(*displayed).each do |size|
          next if only && !only.include?(size)

          dest = path_for(key_for(size, storage_key))
          next if !force && File.file?(dest)

          ok = make_copy(source, dest, size, focal, displayed: displayed, content_type: content_type)
          (ok ? result[:written] : result[:failed]) << size
        end
        result.merge(present: existing(storage_key).keys)
      rescue StandardError => e
        warn "ImageVariants error for #{storage_key}: #{e.message}"
        { present: [], written: [], failed: [] }
      end

      def copyable?(storage_key, content_type)
        available? && eligible?(content_type) && safe_key?(storage_key)
      end

      # One size failing is reported and must not stop the others. Returns
      # whether the copy was written.
      def make_copy(source, dest, size, focal, image)
        write_copy(source, dest, size, focal, image)
        true
      rescue StandardError => e
        warn "ImageVariants error for #{dest.delete_prefix(base_path)} (#{size}): #{e.message}"
        false
      end

      # Returns [:made | :skipped | :failed, copies newly made].
      def backfill_asset(asset, force)
        return [:skipped, 0] unless eligible?(asset.content_type)

        width, height = dimensions(path_for(asset.storage_key))
        return [:failed, 0] unless width && height

        asset.update_columns(width: width, height: height) if [asset.width, asset.height] != [width, height]
        result = with_square_lock(asset.storage_key) { backfill_copies(asset, force) }
        failed = result[:failed].any? || result[:present].size < wanted(width, height).size
        [failed ? :failed : :made, result[:written].size]
      end

      # Read the point again under the lock: one saved meanwhile must win.
      def backfill_copies(asset, force)
        current = V7CMS::Asset.find_by(id: asset.id) || asset
        make_copies(asset.storage_key, asset.content_type, force: force, focal: current.focal, only: nil)
      end

      def wanted(width, height)
        sizes = WIDTHS.select { |_, w| width > w }.keys
        sizes += SQUARE.select { |_, s| width >= s && height >= s }.keys
        sizes
      end

      def write_copy(source, dest, size, focal, image)
        FileUtils.mkdir_p(File.dirname(dest))
        tmp = File.join(File.dirname(dest), ".#{SecureRandom.hex(6)}.tmp#{File.extname(dest)}")
        begin
          # Everything but the ICC colour profile is removed, so wide-gamut
          # photos keep their colours. One thread each keeps a busy server calm.
          pipeline = ImageProcessing::MiniMagick.source(source).loader(loader: CODERS.fetch(image[:content_type].to_s))
                                                .limits(thread: 1).auto_orient.append('+profile', '!icc,*')
          pipeline = pipeline.saver(quality: QUALITY) if QUALITY_TYPES.include?(File.extname(dest).downcase)
          pipeline = resize(pipeline, size, focal, image[:displayed])
          pipeline.call(destination: tmp)
          File.rename(tmp, dest)
        ensure
          FileUtils.rm_f(tmp)
        end
      end

      def resize(pipeline, size, focal, displayed)
        return pipeline.resize_to_limit(WIDTHS[size], nil) if WIDTHS.key?(size)

        edge = SQUARE.fetch(size)
        return pipeline.resize_to_fill(edge, edge, gravity: crop_gravity) unless focal

        square_around(pipeline, edge, focal, displayed)
      end

      # The one place that decides which part of the image the square keeps
      # when there is no focal point.
      def crop_gravity
        'Center'
      end

      # Scales so the short side is edge, then keeps the edge x edge window
      # along the long axis centred on the focal coordinate, held inside the
      # image. focal is relative to the displayed (auto-oriented) image.
      def square_around(pipeline, edge, focal, size)
        width, height = size
        scale = edge.to_f / [width, height].min
        scaled = [(width * scale).round, (height * scale).round].map { |n| [n, edge].max }
        x, y = crop_offset(scaled, edge, focal)
        # Resize to exactly the size the offset was worked out against ("!"),
        # so a window clamped to the far edge cannot run past it.
        pipeline.resize("#{scaled[0]}x#{scaled[1]}!").crop("#{edge}x#{edge}+#{x}+#{y}").repage('0x0')
      end

      # The window's top-left corner within the scaled image.
      def crop_offset(scaled, edge, focal)
        scaled.zip(focal).map do |extent, fraction|
          ((fraction * extent) - (edge / 2.0)).round.clamp(0, [extent - edge, 0].max)
        end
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
