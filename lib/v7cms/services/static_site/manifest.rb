# frozen_string_literal: true

module V7CMS
  module StaticSite
    # The list of public outputs that are built as files. Later roadmap
    # sections add the home page, list pages, feeds, sitemap and 404 here.
    module Manifest
      OWNED_GLOBS = ['posts/**/index.html', 'pages/**/index.html'].freeze

      module_function

      def file_for(path)
        case path
        when %r{\A/posts/([^/]+)\z}
          "posts/#{Regexp.last_match(1)}/index.html"
        when %r{\A/pages/(.+)\z}
          "pages/#{Regexp.last_match(1)}/index.html"
        end
      end

      def paths
        post_paths + page_paths
      end

      def post_paths
        V7CMS::Post.published.pluck(:slug).map { |slug| "/posts/#{slug}" }
      end

      def page_paths
        V7CMS::Page.published.reject(&:uses_layout_template?).map { |page| "/pages/#{page.full_slug_path}" }
      end
    end
  end
end
