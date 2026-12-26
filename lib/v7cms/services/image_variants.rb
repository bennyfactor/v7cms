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
      def generate(storage_key, content_type:, force: false, **)
        return [] unless available? && eligible?(content_type) && safe_key?(storage_key)

        source = path_for(storage_key)
        return [] unless File.file?(source)

        width, height = dimensions(source)
        return [] unless width && height

        wanted(width, height).each do |size|
          dest = path_for(key_for(size, storage_key))
          next if !force && File.file?(dest)

          write_copy(source, dest, size)
        end
        existing(storage_key).keys
      rescue StandardError => e
        warn "ImageVariants error for #{storage_key}: #{e.message}"
        []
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

      # Returns [:made | :skipped | :failed, copies newly made].
      def backfill_asset(asset, force)
        return [:skipped, 0] unless eligible?(asset.content_type)

        width, height = dimensions(path_for(asset.storage_key))
        return [:failed, 0] unless width && height

        asset.update_columns(width: width, height: height) if [asset.width, asset.height] != [width, height]
        before = existing(asset.storage_key).size
        present = generate(asset.storage_key, content_type: asset.content_type, force: force)
        return [:failed, 0] if present.size < wanted(width, height).size

        [:made, force ? present.size : present.size - before]
      end

      def wanted(width, height)
        sizes = WIDTHS.select { |_, w| width > w }.keys
        sizes += SQUARE.select { |_, s| width >= s && height >= s }.keys
        sizes
      end

      def write_copy(source, dest, size)
        FileUtils.mkdir_p(File.dirname(dest))
        tmp = File.join(File.dirname(dest), ".#{SecureRandom.hex(6)}.tmp#{File.extname(dest)}")
        begin
          pipeline = ImageProcessing::MiniMagick.source(source).auto_orient.strip
          pipeline = pipeline.saver(quality: QUALITY) if QUALITY_TYPES.include?(File.extname(dest).downcase)
          pipeline = resize(pipeline, size)
          pipeline.call(destination: tmp)
          File.rename(tmp, dest)
        ensure
          FileUtils.rm_f(tmp)
        end
      end

      def resize(pipeline, size)
        if WIDTHS.key?(size)
          pipeline.resize_to_limit(WIDTHS[size], nil)
        else
          edge = SQUARE.fetch(size)
          pipeline.resize_to_fill(edge, edge, gravity: crop_gravity)
        end
      end

      # The one place that decides which part of the image the square keeps.
      # A per-image focal point can replace this later.
      def crop_gravity
        'Center'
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
