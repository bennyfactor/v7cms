# frozen_string_literal: true

require 'builder'

module V7CMS
  class FeedGenerator
    FEED_LIMIT = 20

    def self.generate_rss
      new.generate_rss
    end

    def self.generate_atom
      new.generate_atom
    end

    def initialize(base_url: nil)
      @settings = V7CMS::Setting.instance
      @posts = V7CMS::Post.published.recent.includes(:published_version).limit(FEED_LIMIT).to_a
      @base_url = base_url
    end

    def generate_rss
      xml = Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: '1.0', encoding: 'UTF-8'

      xml.rss version: '2.0', 'xmlns:atom' => 'http://www.w3.org/2005/Atom' do
        xml.channel do
          xml.title @settings.site_title
          xml.description @settings.meta_description
          xml.link site_url
          xml.language 'en-us'
          xml.lastBuildDate(feed_time.rfc822)
          xml.tag! 'atom:link', href: "#{site_url}/feed/rss", rel: 'self', type: 'application/rss+xml'

          @posts.each do |post|
            xml.item do
              xml.title post.published_version.title
              xml.link post_url(post)
              xml.description post.published_version.content
              xml.pubDate post.created_at.rfc822
              xml.guid post_url(post), isPermaLink: 'true'
            end
          end
        end
      end
    end

    def generate_atom
      xml = Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: '1.0', encoding: 'UTF-8'

      xml.feed xmlns: 'http://www.w3.org/2005/Atom' do
        xml.title @settings.site_title
        xml.subtitle @settings.meta_description
        xml.link href: site_url
        xml.link href: "#{site_url}/feed/atom", rel: 'self'
        xml.id site_url
        xml.updated(feed_time.iso8601)

        if @settings.site_author.present?
          xml.author do
            xml.name @settings.site_author
          end
        end

        @posts.each do |post|
          xml.entry do
            xml.title post.published_version.title
            xml.link href: post_url(post)
            xml.id post_url(post)
            xml.published post.created_at.iso8601
            xml.updated post.published_version.created_at.iso8601
            xml.content post.published_version.content, type: 'html'
          end
        end
      end
    end

    private

    # The feed-level time (RSS lastBuildDate, Atom updated). It is the latest of:
    # the newest published version among the listed posts (a publish or
    # republish), the settings row's updated_at (title, description, site URL),
    # and feeds_changed_at, which Post stamps when a post is unpublished,
    # deleted or renamed while published. A saved draft touches none of them, and
    # nothing reads the clock, so a built file and a later request agree.
    # With none of them (no settings row yet) it is the epoch.
    def feed_time
      (V7CMS::Setting.feed_change_times + [newest_published_at]).compact.max || Time.at(0).utc
    end

    def newest_published_at
      @posts.map { |post| post.published_version.created_at }.max
    end

    def site_url
      @base_url || ENV.fetch('SITE_URL', 'http://localhost:9292')
    end

    def post_url(post)
      "#{site_url}#{V7CMS::StaticSite::Renderer.encode_path("/posts/#{post.slug}")}"
    end
  end
end
