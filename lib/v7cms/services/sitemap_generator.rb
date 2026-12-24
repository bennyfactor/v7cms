# frozen_string_literal: true

require 'builder'

module V7CMS
  # Builds the sitemap: the home page, every published post and every
  # published page as absolute URLs under the site URL. The order is stable
  # (posts by slug, pages by full path) so the same site always produces the
  # same bytes. lastmod is the time the live version was published, so saving
  # a draft changes nothing. A layout page (a blog list, say) shows posts, so
  # it changes with them and not with a new version of its own: it has no
  # lastmod. All text goes through the XML builder.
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
        posts.each { |post| entry(xml, "/posts/#{post.slug}", post.published_version) }
        pages.each do |page|
          entry(xml, "/pages/#{page.full_slug_path}", page.published_version, lastmod: !page.uses_layout_template?)
        end
      end
    end

    private

    def entry(xml, path, version, lastmod: true)
      xml.url do
        xml.loc "#{@base_url}#{V7CMS::StaticSite::Renderer.encode_path(path)}"
        xml.lastmod version.created_at.utc.iso8601 if lastmod
      end
    end

    def posts
      V7CMS::Post.published.includes(:published_version).order(:slug).select(&:addressable_slug?)
    end

    def pages
      V7CMS::Page.published.includes(:published_version).order(:full_slug_path)
    end
  end
end
