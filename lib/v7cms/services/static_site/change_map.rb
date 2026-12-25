# frozen_string_literal: true

module V7CMS
  module StaticSite
    # Decides which built files a changed record affects. The rules are
    # coarse on purpose: a full rebuild of a small site is cheap, and a stale
    # page is worse than a redundant write.
    #
    # Settings, themes, menus, forms and pages change every built file. A post
    # changes its own page and the list paths (the home page and every
    # published layout page), because lists show posts. A tag or post tag
    # changes only the list paths. A comment changes only its post's page.
    #
    # A post also changes the feeds and the sitemap. They are always queued: the
    # builder writes them only when the site URL is set and removes any file left
    # from before it was cleared. Tags, post tags and comments do not
    # appear in them. A page change or a setting change is site-wide, so it
    # rebuilds them with everything else.
    module ChangeMap
      SITE_WIDE = %w[
        V7CMS::Setting V7CMS::Theme V7CMS::Menu V7CMS::MenuItem
        V7CMS::Form V7CMS::FormField V7CMS::Page
      ].freeze

      module_function

      def paths_for(record)
        return :all if SITE_WIDE.include?(record.class.name)
        return post_paths(record) if record.is_a?(V7CMS::Post)
        return list_paths if record.is_a?(V7CMS::Tag) || record.is_a?(V7CMS::PostTag)
        return comment_paths(record) if record.is_a?(V7CMS::Comment)
        return redirect_paths(record) if record.is_a?(V7CMS::Redirect)

        []
      end

      # A comment shows only on the pages of posts it was listed on during the
      # transaction (its own post, and any it left), never in menus or lists, so
      # it never triggers a full rebuild.
      # Paths the builder cannot write (an unbuildable slug) are dropped.
      # The posts are read fresh: the comment's loaded post may carry a slug
      # from before a rename.
      def comment_paths(comment)
        ids = [comment.post_id, *comment.static_stale_post_ids].compact.uniq
        V7CMS::Post.where(id: ids).map { |post| "/posts/#{post.slug}" }.uniq.select { |path| Manifest.file_for(path) }
      end

      # A redirect takes over its short path: the app answers 301 there, so a
      # built file for that path (the sitemap is the one case) is removed, and
      # it has to be built again once the redirect is deleted or moved away.
      def redirect_paths(redirect)
        paths = [redirect.short_path, *redirect.static_stale_short_paths, *redirect.previous_changes['short_path']]
        # A row saved before trailing slashes were normalized may end in "/";
        # the app and the Apache rule treat it as the path without the slash.
        paths.compact.map { |path| path.sub(%r{/+\z}, '') }.uniq.select { |path| Manifest.file_for(path) }
      end

      # The home page and every published page that uses a layout template.
      # Paths the builder cannot write are dropped.
      def list_paths
        pages = V7CMS::Page.published.select(&:uses_layout_template?).map { |page| "/pages/#{page.full_slug_path}" }
        ['/', *pages].select { |path| Manifest.file_for(path) }
      end

      # The feeds and the sitemap list posts. The builder skips them (and removes
      # their files) while the site URL is blank; the dynamic routes answer then.
      def feed_paths
        Manifest::FEED_AND_SITEMAP_PATHS
      end

      def post_paths(post)
        return :all if V7CMS::MenuItem.exists?(linkable_type: 'V7CMS::Post', linkable_id: post.id)

        slugs = [post.slug, *post.static_stale_slugs]
        slugs << post.previous_changes['slug'].first if post.previous_changes.key?('slug')
        slugs.compact.uniq.map { |slug| "/posts/#{slug}" } + list_paths + feed_paths
      end
    end
  end
end
