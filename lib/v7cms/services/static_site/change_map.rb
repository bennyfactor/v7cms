# frozen_string_literal: true

module V7CMS
  module StaticSite
    # Decides which built files a changed record affects. The rules are
    # coarse on purpose: a full rebuild of a small site is cheap, and a stale
    # page is worse than a redundant write.
    module ChangeMap
      SITE_WIDE = %w[
        V7CMS::Setting V7CMS::Theme V7CMS::Menu V7CMS::MenuItem
        V7CMS::Form V7CMS::FormField V7CMS::Page
      ].freeze

      module_function

      def paths_for(record)
        return :all if SITE_WIDE.include?(record.class.name)
        return post_paths(record) if record.is_a?(V7CMS::Post)
        return comment_paths(record) if record.is_a?(V7CMS::Comment)

        []
      end

      # A comment shows only on its own post's page, never in menus or lists, so
      # it never triggers a full rebuild. Paths the builder cannot write (an
      # unbuildable slug) are dropped.
      def comment_paths(comment)
        return [] unless comment.post

        ["/posts/#{comment.post.slug}"].select { |path| Manifest.file_for(path) }
      end

      def post_paths(post)
        return :all if V7CMS::MenuItem.exists?(linkable_type: 'V7CMS::Post', linkable_id: post.id)

        slugs = [post.slug, *post.static_stale_slugs]
        slugs << post.previous_changes['slug'].first if post.previous_changes.key?('slug')
        slugs.compact.uniq.map { |slug| "/posts/#{slug}" }
      end
    end
  end
end
