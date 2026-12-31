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
    CONTENT_WIDTH = 896
    IMAGE_SIZES = "(max-width: #{CONTENT_WIDTH}px) 100vw, #{CONTENT_WIDTH}px".freeze
    # The hero is a fixed-height box (h-64, h-80 from md: 320px) as wide as the
    # column, so for a very wide image the height decides how many pixels are
    # needed. At width / height above CONTENT_WIDTH / 320 the width copies would
    # have to be enlarged to fill the box; such a hero keeps the original.
    HERO_HEIGHT = 320
    # Below Tailwind's md breakpoint (768px) the box is h-64, 256px tall.
    HERO_HEIGHT_SMALL = 256
    MD_BREAKPOINT = 768

    # Matches, in document order, the things that decide whether an <img> is
    # real markup: comments, raw-text containers whose content is not markup,
    # then every other start tag as a whole, including its quoted attribute
    # values (which may hold ">" or text that looks like a tag).
    SCAN = %r{
      (?<skip><!--.*?(?:-->|\z)
        |<(?<raw>script|style|textarea|template)\b(?:"[^"]*"|'[^']*'|[^>"'])*+>.*?(?:</\k<raw>\s*>|\z))
      |(?<tag><(?<name>[a-z][^\s/>]*)(?:"[^"]*"|'[^']*'|[^>"'])*+>)
    }imx

    # Returns the html with srcset, sizes, loading and decoding added to each
    # qualifying <img>, and loading="lazy" added to each <iframe> (a video
    # player) that does not say how to load. Only those tags change: every
    # other byte, and every tag that does not qualify, comes back exactly as
    # given.
    def responsive_content(html)
      return html if html.nil?

      lazy_frames(responsive_images(html))
    end

    # { srcset:, sizes: } for a single upload URL (the page hero image), or nil.
    # A hero image must be an absolute URL, so one that points at this site's
    # own /upload/ (site_url) counts as a local upload; the srcset URLs are
    # root-relative.
    def responsive_srcset(url, site_url: nil)
      key = key_from_src(local_path(url, site_url))
      return unless key

      width, height = original_sizes([key])[key]
      return unless width && height && width * HERO_HEIGHT <= height * CONTENT_WIDTH

      srcset = srcset_for(key, width)
      { srcset: srcset, sizes: hero_sizes(width, height) } if srcset
    end

    private

    def responsive_images(html)
      return html if !html.match?(/<img/i) || !html.include?(UPLOAD_PREFIX)

      candidates = start_tags(html, 'img').filter_map { |at, text| (info = image_info(text)) && [at, text, *info] }
      candidates.empty? ? html : rewrite(html, candidates)
    end

    # A player off screen costs nothing until the reader scrolls near it.
    def lazy_frames(html)
      return html unless html.match?(/<iframe/i)

      out = html.dup
      start_tags(html, 'iframe').reverse_each do |at, text|
        node = Nokogiri::HTML::DocumentFragment.parse(text).at('iframe')
        next if node.nil? || node.attribute_nodes.any? { |a| a.name.casecmp?('loading') }

        tail = text[%r{\s*(?:(?<=["'\s])/)?>\z}]
        out[at, text.length] = "#{text[0...-tail.length]} loading=\"lazy\"#{tail}"
      end
      out == html ? html : out
    end

    # The box is object-cover and as wide as the column (at most CONTENT_WIDTH),
    # so to fill it the image must be as wide as the box and as wide as the
    # box's height scaled by the image's proportions. a and b are that second
    # figure at the small and the md box height.
    def hero_sizes(width, height)
      a = (HERO_HEIGHT_SMALL * width.to_f / height).ceil
      b = (HERO_HEIGHT * width.to_f / height).ceil
      "(max-width: #{MD_BREAKPOINT - 1}px) max(100vw, #{a}px), (max-width: #{CONTENT_WIDTH}px) max(100vw, #{b}px), " \
        "max(#{CONTENT_WIDTH}px, #{b}px)"
    end

    # [offset, text] of each start tag of that name (img, iframe) that is real
    # markup. Every other tag is consumed whole, so text inside its attributes
    # is never looked at. A stray quote in an unquoted value of such a tag can
    # make a match swallow later tags; such a match (one with a "<" after its
    # first character) is not a single tag, so scanning resumes right after its
    # "<name" instead.
    #
    # An <iframe> is handled more carefully, because a "<" inside it can be
    # legitimate (srcdoc holds markup) and what follows its start tag is text,
    # not markup: one with a "<" in it is left alone as a whole, and scanning
    # resumes at its end tag either way, so nothing inside an iframe is taken
    # for a tag. An iframe with no end tag runs to the end of the content.
    def start_tags(html, name)
      found = []
      pos = 0
      while (match = SCAN.match(html, pos))
        text = match[:tag]
        wanted = text && match[:name].casecmp?(name)
        stray = wanted && text.index('<', 1)
        found << [match.begin(:tag), text] if wanted && !stray
        pos = scan_from(html, match, name, wanted, stray)
      end
      found
    end

    def scan_from(html, match, name, wanted, stray)
      return match.end(0) unless wanted
      return html.index(%r{</iframe\s*>}i, match.end(0)) || html.length if name.casecmp?('iframe')

      stray ? match.begin(0) + name.length + 1 : match.end(0)
    end

    def rewrite(html, candidates)
      sizes = original_sizes(candidates.map(&:last).uniq)
      out = html.dup
      candidates.reverse_each do |at, text, attrs, key|
        width = sizes[key]&.first
        srcset = width && srcset_for(key, width)
        out[at, text.length] = with_attributes(text, attrs, srcset, sizes_for(width)) if srcset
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

    def with_attributes(text, present, srcset, sizes)
      added = { 'srcset' => srcset, 'sizes' => sizes, 'loading' => 'lazy', 'decoding' => 'async' }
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

    # The sizes attribute describes the width the image is shown at: the column,
    # or the original's own width when that is narrower (the browser would
    # otherwise stretch a small image to the column).
    def sizes_for(original_width)
      shown = [CONTENT_WIDTH, original_width].min
      "(max-width: #{shown}px) 100vw, #{shown}px"
    end

    # { storage key => [width, height] } of the originals as displayed. A size
    # comes from the Asset record, and from the file when the record has none;
    # one that is still unknown stays nil, and an image with an unknown width
    # is left alone, because its natural width decides how it is shown.
    def original_sizes(keys)
      recorded = V7CMS::Asset.where(storage_key: keys).pluck(:storage_key, :width, :height).to_h { |key, w, h| [key, [w, h]] }
      keys.to_h do |key|
        size = recorded[key] || [nil, nil]
        size = file_size(key).zip(size).map { |from_file, from_record| from_record || from_file } unless size.all?
        [key, size]
      end
    end

    def file_size(key)
      V7CMS::ImageVariants.dimensions(File.join(V7CMS::Asset.storage_adapter.base_path, key)) || [nil, nil]
    end

    # A srcset makes a browser ignore src, so it must never leave the original
    # out of reach: every width narrower than the original must exist.
    def srcset_for(key, original_width)
      copies = V7CMS::ImageVariants.existing(key)
      widths = V7CMS::ImageVariants::WIDTHS
      sizes = widths.select { |_, w| original_width > w }.keys
      return unless usable_run?(sizes, copies)

      entries = sizes.map { |size| "#{encode_upload_url(copies[size])} #{widths[size]}w" }
      entries << "#{encode_upload_url(UPLOAD_PREFIX + key)} #{original_width}w" if original_width <= widths.values.max
      entries.join(', ')
    rescue StandardError => e
      # One image that cannot be looked at must not fail the whole page.
      warn "responsive images: skipped #{key.inspect}: #{e.class}"
      nil
    end

    def usable_run?(sizes, copies)
      sizes.any? && sizes.all? { |size| copies[size] }
    end

    def encode_upload_url(path)
      path.split('/').map { |segment| ERB::Util.url_encode(segment) }.join('/')
    end
  end
end
