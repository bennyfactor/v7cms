# frozen_string_literal: true

require 'fastimage'
require 'fileutils'
require 'securerandom'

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

    class << self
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
      # ImageMagick is missing, the type is ineligible, or anything fails.
      # width and height are accepted for older callers but never trusted: the
      # decision is made from the file itself.
      # focal is [x, y] as fractions of the displayed width and height, or nil
      # for a centre crop; it only affects the square copy.
      def generate(storage_key, content_type:, force: false, focal: nil, **)
        make_copies(storage_key, content_type, force: force, focal: focal, only: nil)
      end

      # Remakes just the square copy, cropped around focal (nil: the centre).
      # The old copy stays in place until the new one is written.
      def remake_square(storage_key, content_type:, focal: nil)
        make_copies(storage_key, content_type, force: true, focal: focal, only: SQUARE.keys)
      end

      def existing(storage_key)
        return {} unless safe_key?(storage_key)

        sizes.each_with_object({}) do |size, found|
          found[size] = url_for(size, storage_key) if File.file?(path_for(key_for(size, storage_key)))
        end
      end

      def delete(storage_key)
        return unless safe_key?(storage_key)

        root = File.join(base_path, DIR)
        sizes.each do |size|
          path = path_for(key_for(size, storage_key))
          FileUtils.rm_f(path)
          dir = File.dirname(path)
          while dir.start_with?("#{root}/") && Dir.exist?(dir) && Dir.empty?(dir)
            Dir.rmdir(dir)
            dir = File.dirname(dir)
          end
        end
      end

      # Makes missing copies (all of them when force) for every image asset.
      # Returns counts. Removes the old query-resize cache if present.
      def backfill(force: false)
        counts = { looked_at: 0, made: 0, skipped: 0, failed: 0 }
        V7CMS::Asset.images.find_each do |asset|
          counts[:looked_at] += 1
          outcome, made = backfill_asset(asset, force)
          counts[outcome] += 1 if outcome != :made
          counts[:made] += made
        end
        FileUtils.rm_rf(File.join(base_path, '.cache'))
        counts
      end

      private

      def make_copies(storage_key, content_type, force:, focal:, only:)
        return [] unless available? && eligible?(content_type) && safe_key?(storage_key)

        source = path_for(storage_key)
        return [] unless File.file?(source)

        width, height = dimensions(source)
        return [] unless width && height

        wanted(width, height).each do |size|
          next if only && !only.include?(size)

          dest = path_for(key_for(size, storage_key))
          next if !force && File.file?(dest)

          write_copy(source, dest, size, focal, [width, height])
        end
        existing(storage_key).keys
      rescue StandardError => e
        warn "ImageVariants error for #{storage_key}: #{e.message}"
        []
      end

      # Returns [:made | :skipped | :failed, copies newly made].
      def backfill_asset(asset, force)
        return [:skipped, 0] unless eligible?(asset.content_type)

        width, height = dimensions(path_for(asset.storage_key))
        return [:failed, 0] unless width && height

        asset.update_columns(width: width, height: height) if [asset.width, asset.height] != [width, height]
        before = existing(asset.storage_key).size
        present = generate(asset.storage_key, content_type: asset.content_type, force: force, focal: asset.focal)
        return [:failed, 0] if present.size < wanted(width, height).size

        [:made, force ? present.size : present.size - before]
      end

      def wanted(width, height)
        sizes = WIDTHS.select { |_, w| width > w }.keys
        sizes += SQUARE.select { |_, s| width >= s && height >= s }.keys
        sizes
      end

      def write_copy(source, dest, size, focal, displayed)
        FileUtils.mkdir_p(File.dirname(dest))
        tmp = File.join(File.dirname(dest), ".#{SecureRandom.hex(6)}.tmp#{File.extname(dest)}")
        begin
          pipeline = ImageProcessing::MiniMagick.source(source).auto_orient.strip
          pipeline = pipeline.saver(quality: QUALITY) if QUALITY_TYPES.include?(File.extname(dest).downcase)
          pipeline = resize(pipeline, size, focal, displayed)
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
