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

    # Matches, in document order, the things that decide whether an <img> is
    # real markup: comments, and raw-text containers whose content is not
    # markup, then <img> tags (with quoted values that may contain ">").
    SCAN = %r{
      (?<skip><!--.*?(?:-->|\z)
        |<(?<raw>script|style|textarea|template)\b.*?(?:</\k<raw>\s*>|\z))
      |(?<img><img\b(?:"[^"]*"|'[^']*'|[^>"'])*>)
    }imx

    # Returns the html with srcset, sizes, loading and decoding added to each
    # qualifying <img>. Only those tags change: every other byte, and every
    # image that does not qualify, comes back exactly as given.
    def responsive_content(html)
      return html if html.nil? || !html.match?(/<img/i) || !html.include?(UPLOAD_PREFIX)

      candidates = image_tags(html).filter_map { |at, text| (info = image_info(text)) && [at, text, *info] }
      return html if candidates.empty?

      rewrite(html, candidates)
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

    # [offset, text] of each <img> tag that is real markup. A stray quote in an
    # unquoted value can make a match swallow later tags; such a match (one with
    # a "<" after its first character) is not a single tag, so scanning resumes
    # right after its "<img" instead.
    def image_tags(html)
      found = []
      pos = 0
      while (match = SCAN.match(html, pos))
        text = match[:img]
        stray = text&.index('<', 1)
        pos = stray ? match.begin(0) + 4 : match.end(0)
        found << [match.begin(:img), text] if text && !stray
      end
      found
    end

    def rewrite(html, candidates)
      widths = original_widths(candidates.map(&:last).uniq)
      out = html.dup
      candidates.reverse_each do |at, text, attrs, key|
        srcset = srcset_for(key, widths[key])
        out[at, text.length] = with_attributes(text, attrs, srcset) if srcset
      end
      out == html ? html : out
    end

    # [attribute names present (lowercase), storage key] for an <img> tag that
    # is a plain upload with no srcset; nil otherwise.
    def image_info(text)
      node = Nokogiri::HTML::DocumentFragment.parse(text).at('img')
      return unless node && !node['srcset']

      key = key_from_src(node['src'])
      [node.attribute_nodes.map { |a| a.name.downcase }, key] if key
    end

    def with_attributes(text, present, srcset)
      added = { 'srcset' => srcset, 'sizes' => IMAGE_SIZES, 'loading' => 'lazy', 'decoding' => 'async' }
      extra = added.except(*present).map { |name, value| %( #{name}="#{ERB::Util.html_escape(value)}") }.join
      tail = text[%r{\s*(?:(?<=["'\s])/)?>\z}]
      "#{text[0...-tail.length]}#{extra}#{tail}"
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
      return if key.empty? || key.include?("\0") || key.start_with?("#{V7CMS::ImageVariants::DIR}/") || key.split('/').include?('..')

      key
    rescue ArgumentError
      nil
    end

    def original_widths(keys)
      V7CMS::Asset.where(storage_key: keys).pluck(:storage_key, :width).to_h
    end

    # A srcset makes a browser ignore src, so it must never leave the original
    # out of reach. With a known original width every width narrower than it
    # must exist; without one, the copies that exist must run up from the
    # smallest with no gap, and nothing else is added.
    def srcset_for(key, original_width)
      copies = V7CMS::ImageVariants.existing(key)
      widths = V7CMS::ImageVariants::WIDTHS
      sizes = original_width ? widths.select { |_, w| original_width > w }.keys : widths.keys.select { |size| copies[size] }
      return unless usable_run?(sizes, copies, original_width)

      entries = sizes.map { |size| "#{encode_upload_url(copies[size])} #{widths[size]}w" }
      entries << "#{encode_upload_url(UPLOAD_PREFIX + key)} #{original_width}w" if original_width && original_width <= widths.values.max
      entries.join(', ')
    rescue StandardError => e
      # One image that cannot be looked at must not fail the whole page.
      warn "responsive images: skipped #{key.inspect}: #{e.class}"
      nil
    end

    def usable_run?(sizes, copies, original_width)
      return false if sizes.empty? || !sizes.all? { |size| copies[size] }

      original_width || sizes == V7CMS::ImageVariants::WIDTHS.keys.first(sizes.size)
    end

    def encode_upload_url(path)
      path.split('/').map { |segment| ERB::Util.url_encode(segment) }.join('/')
    end
  end
end
