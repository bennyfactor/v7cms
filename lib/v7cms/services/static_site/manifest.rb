# frozen_string_literal: true

module V7CMS
  module StaticSite
    # The list of public outputs that are built as files: the home page, the
    # published posts, and the published pages (standard and layout pages).
    # The feeds and the sitemap are built too, but only once the site URL is set:
    # they need absolute URLs, and a build has no request to take them from.
    # The not-found page is built too, as 404.built (not 404.html, which a site may keep itself): Apache shows it for any URL the app does not serve.
    module Manifest
      # The only top-level directories under public/ the builder writes to or
      # removes from, plus the only files it writes at the top level (the home
      # page, the 404 page and the sitemap) and in feed/ (the two feeds). The feed and sitemap
      # files end in .built on purpose: no built file may have the path of a URL
      # the app routes (/feed/rss, /sitemap), because Sinatra serves a file in
      # its public folder before it runs any route, which would freeze the feed.
      # They avoid .xml too: the generated .htaccess answers 404 for .xml inside
      # subdirectories. Nothing else at the top level of public/, and nothing
      # else in feed/, is ever written or deleted.
      OWNED_DIRS = %w[posts pages].freeze
      ROOT_FILE = 'index.html'
      NOT_FOUND_FILE = '404.built'
      ROOT_FILES = [ROOT_FILE, NOT_FOUND_FILE, 'sitemap.built'].freeze
      FEED_FILES = %w[feed/rss.built feed/atom.built].freeze
      OWNED_GLOBS = (OWNED_DIRS.map { |dir| "#{dir}/**/index.html" } + ROOT_FILES + FEED_FILES).freeze
      FEED_AND_SITEMAP_PATHS = %w[/feed/rss /feed/atom /sitemap.xml].freeze

      # These mirror the rewrite rules in templates/htaccess.template. Apache
      # serves nothing else from posts/ and pages/, so nothing else is built.
      # Slugs with % or whitespace are left to the dynamic route: the router
      # would decode them to a different slug. A backslash is left to it too:
      # the middleware rejects the encoded path, so the dynamic route answers
      # 404 and a built file would contradict it. Other characters, including
      # non-ASCII and brackets, are built: the Renderer percent-encodes them
      # like a browser does, and Apache decodes the path before the rewrite
      # rule matches it against the file name.
      POST_PATH = %r{\A/posts/([^/.?#%\\\s]+)\z}
      PAGE_PATH = %r{\A/pages/([a-z0-9-]+(?:/[a-z0-9-]+)*)\z}

      module_function

      def file_for(path)
        case path
        when '/'
          ROOT_FILE
        when '/404.html'
          NOT_FOUND_FILE
        when '/feed/rss'
          'feed/rss.built'
        when '/feed/atom'
          'feed/atom.built'
        when '/sitemap.xml'
          'sitemap.built'
        when POST_PATH
          "posts/#{Regexp.last_match(1)}/index.html"
        when PAGE_PATH
          "pages/#{Regexp.last_match(1)}/index.html"
        end
      end

      def paths
        (['/', '/404.html'] + post_paths + page_paths + feed_paths).select { |path| file_for(path) }
      end

      # False for the feeds and the sitemap while the Site URL is blank.
      def buildable?(path)
        !FEED_AND_SITEMAP_PATHS.include?(path) || site_url_set?
      end

      def feed_paths
        site_url_set? ? FEED_AND_SITEMAP_PATHS : []
      end

      # Reads the row without creating it: this runs inside model commit hooks,
      # and creating the Setting row there would queue a full rebuild.
      def site_url_set?
        V7CMS::Setting.configured_site_url.present?
      end

      def post_paths
        V7CMS::Post.published.pluck(:slug).map { |slug| "/posts/#{slug}" }
      end

      def page_paths
        V7CMS::Page.published.map { |page| "/pages/#{page.full_slug_path}" }
      end
    end
  end
end
