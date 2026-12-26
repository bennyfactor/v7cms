# frozen_string_literal: true

require 'cgi'
require 'erb'
require 'nokogiri'

module V7CMS
  # Gives local upload images in rendered content a srcset built from the sized
  # copies that exist on disk, so a browser downloads the smallest file that
  # fits. Only used where the public HTML is rendered, never for stored content.
  module ResponsiveImagesHelper
    UPLOAD_PREFIX = '/upload/'
    # The layout's content column is Tailwind max-w-4xl (896px).
    IMAGE_SIZES = '(max-width: 896px) 100vw, 896px'

    # Returns the html with srcset, sizes, loading and decoding added to each
    # qualifying <img>. The very same string comes back when nothing changes.
    def responsive_content(html)
      return html if html.nil? || !html.include?('<img') || !html.include?(UPLOAD_PREFIX)

      fragment = Nokogiri::HTML::DocumentFragment.parse(html)
      candidates = upload_images(fragment)
      return html if candidates.empty?

      widths = original_widths(candidates.map(&:last).uniq)
      changed = candidates.count { |tag, key| srcset_added?(tag, srcset_for(key, widths[key])) }
      changed.zero? ? html : fragment.to_html
    end

    # { srcset:, sizes: } for a single upload URL (the page hero image), or nil.
    # A hero image must be an absolute URL, so one that points at this site's
    # own /upload/ (site_url) counts as a local upload; the srcset URLs are
    # root-relative.
    def responsive_srcset(url, site_url: nil)
      key = key_from_src(local_path(url, site_url))
      return unless key

      srcset = srcset_for(key, original_widths([key])[key])
      { srcset: srcset, sizes: IMAGE_SIZES } if srcset
    end

    private

    # [img node, storage key] for each image that is a plain upload with no srcset.
    def upload_images(fragment)
      fragment.css('img').reject { |tag| tag['srcset'] }.map { |tag| [tag, key_from_src(tag['src'])] }.select(&:last)
    end

    def srcset_added?(tag, srcset)
      return false unless srcset

      tag['srcset'] = srcset
      tag['sizes'] = IMAGE_SIZES
      tag['loading'] ||= 'lazy'
      tag['decoding'] ||= 'async'
      true
    end

    def local_path(url, site_url)
      url = url.to_s
      base = site_url.to_s.chomp('/')
      return url if base.empty? || !url.downcase.start_with?("#{base.downcase}#{UPLOAD_PREFIX}")

      url[base.length..]
    end

    # The storage key of a plain local upload URL, decoded; nil for anything else.
    def key_from_src(src)
      src = src.to_s
      return unless src.start_with?(UPLOAD_PREFIX) && !src.match?(/[?#]/)

      key = CGI.unescapeURIComponent(src.delete_prefix(UPLOAD_PREFIX))
      return if key.empty? || key.start_with?("#{V7CMS::ImageVariants::DIR}/") || key.split('/').include?('..')

      key
    rescue ArgumentError
      nil
    end

    def original_widths(keys)
      V7CMS::Asset.where(storage_key: keys).pluck(:storage_key, :width).to_h
    end

    def srcset_for(key, original_width)
      copies = V7CMS::ImageVariants.existing(key)
      entries = V7CMS::ImageVariants::WIDTHS.filter_map do |size, width|
        "#{encode_upload_url(copies[size])} #{width}w" if copies[size]
      end
      return if entries.empty?

      entries << "#{encode_upload_url(UPLOAD_PREFIX + key)} #{original_width}w" if original_width && original_width <= V7CMS::ImageVariants::WIDTHS.values.max
      entries.join(', ')
    end

    def encode_upload_url(path)
      path.split('/').map { |segment| ERB::Util.url_encode(segment) }.join('/')
    end
  end
end
