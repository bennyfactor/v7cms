# frozen_string_literal: true

module V7CMS
  module StaticSite
    # The list of public outputs that are built as files: the home page, the
    # published posts, and the published pages (standard and layout pages).
    # Later roadmap sections add feeds, sitemap and 404 here.
    module Manifest
      # The only top-level directories under public/ the builder writes to or
      # removes from, and the one top-level file (the home page). Nothing else
      # at the top level of public/ is ever written or deleted.
      OWNED_DIRS = %w[posts pages].freeze
      ROOT_FILE = 'index.html'
      OWNED_GLOBS = (OWNED_DIRS.map { |dir| "#{dir}/**/index.html" } + [ROOT_FILE]).freeze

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
        when POST_PATH
          "posts/#{Regexp.last_match(1)}/index.html"
        when PAGE_PATH
          "pages/#{Regexp.last_match(1)}/index.html"
        end
      end

      def paths
        (['/'] + post_paths + page_paths).select { |path| file_for(path) }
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
