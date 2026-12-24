# frozen_string_literal: true

require 'builder'

module V7CMS
  # Builds the sitemap: the home page, every published post and every
  # published page as absolute URLs under the site URL. The order is stable
  # (posts by slug, pages by full path) so the same site always produces the
  # same bytes. There is no lastmod: a post or page can change without a new
  # content version (an embedded form, a subpage list), so any date taken from
  # the published version could be wrong, and the element is optional. All text
  # goes through the XML builder.
  class SitemapGenerator
    NAMESPACE = 'http://www.sitemaps.org/schemas/sitemap/0.9'

    def self.generate(base_url:)
      new(base_url: base_url).generate
    end

    def initialize(base_url:)
      @base_url = base_url.to_s.chomp('/')
    end

    def generate
      xml = Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: '1.0', encoding: 'UTF-8'

      xml.urlset xmlns: NAMESPACE do
        xml.url { xml.loc "#{@base_url}/" }
        posts.each { |post| entry(xml, "/posts/#{post.slug}") }
        pages.each { |page| entry(xml, "/pages/#{page.full_slug_path}") }
      end
    end

    private

    def entry(xml, path)
      xml.url { xml.loc "#{@base_url}#{V7CMS::StaticSite::Renderer.encode_path(path)}" }
    end

    def posts
      V7CMS::Post.published.order(:slug).select(&:addressable_slug?)
    end

    def pages
      V7CMS::Page.published.order(:full_slug_path)
    end
  end
end
