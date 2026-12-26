# frozen_string_literal: true

require 'securerandom'
require 'fileutils'

module V7CMS
  class ImageVariants
    # Making one sized copy with ImageMagick. Extended onto ImageVariants'
    # singleton; the methods are private there.
    module Conversion
      # Properties removed from every copy (+set works on ImageMagick 6.9 and 7):
      # the comment (a JPEG COM segment, a PNG text chunk) and the dates
      # ImageMagick adds from the file.
      TEXT_PROPERTIES = %w[comment date:create date:modify date:timestamp].freeze
      # Written for PNG copies: no tEXt, zTXt, iTXt or tIME chunk, so no text
      # of any keyword and no modification time comes through from the source.
      PNG_EXCLUDE = 'png:exclude-chunk=tEXt,zTXt,iTXt,tIME'

      private

      def write_copy(source, dest, size, focal, image)
        FileUtils.mkdir_p(File.dirname(dest))
        tmp = File.join(File.dirname(dest), ".#{SecureRandom.hex(6)}.tmp#{File.extname(dest)}")
        begin
          pipeline = square_or_width(base_pipeline(source, image, dest), size, focal, image[:displayed])
          pipeline.call(destination: tmp)
          # Still under the key's lock: a delete takes the same lock, so the
          # original cannot go between this check and the rename.
          raise OriginalGone unless File.file?(source)

          File.rename(tmp, dest)
        ensure
          FileUtils.rm_f(tmp)
        end
      end

      # Everything but the ICC colour profile is removed, so wide-gamut photos
      # keep their colours: +profile drops EXIF, XMP and IPTC, +set drops the
      # comment and other text properties, and for PNG the text and time chunks
      # are not written. One thread each keeps a busy server calm.
      def base_pipeline(source, image, dest)
        ext = File.extname(dest).downcase
        options = ['+profile', '!icc,*'] + TEXT_PROPERTIES.flat_map { |name| ['+set', name] }
        options += ['-define', PNG_EXCLUDE] if ext == '.png'
        pipeline = ImageProcessing::MiniMagick.source(source).loader(loader: CODERS.fetch(image[:content_type].to_s))
                                              .limits(thread: 1).auto_orient.append(*options)
        QUALITY_TYPES.include?(ext) ? pipeline.saver(quality: QUALITY) : pipeline
      end

      def square_or_width(pipeline, size, focal, displayed)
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
    end
  end
end
