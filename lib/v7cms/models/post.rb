module V7CMS
  class Post < ActiveRecord::Base
    include V7CMS::Versionable
    include V7CMS::StaticSiteTracked

    STATUSES = %w[draft ready published].freeze

    has_many :comments, class_name: 'V7CMS::Comment', dependent: :destroy
    has_many :post_tags, class_name: 'V7CMS::PostTag', dependent: :destroy
    # Removing a tag through this association deletes the join rows without
    # running PostTag callbacks, so the post is touched instead: its own commit
    # is then reported and the lists that filter by the tag are rebuilt.
    # tags.delete and tags = [...] run after_remove; tags.clear and
    # tags.delete_all remove in bulk without it, so delete_all is extended.
    has_many :tags, through: :post_tags, class_name: 'V7CMS::Tag',
                    after_remove: ->(post, _tag) { post.touch if post.persisted? } do
      def delete_all(*)
        post = proxy_association.owner
        post.transaction { super.tap { post.touch if post.persisted? } }
      end
    end
    belongs_to :published_version, class_name: 'V7CMS::ContentVersion', optional: true

    validates :title, presence: true
    validates :slug, presence: true, uniqueness: true
    validates :status, inclusion: { in: STATUSES }
    validates :comments_enabled, inclusion: { in: [true, false] }

    before_validation :generate_slug, on: :create
    before_save :flip_to_draft_on_content_change, if: :should_flip_to_draft?
    after_save :remember_previous_slug, if: :saved_change_to_slug?
    after_save :remember_feed_change, if: :feed_visible_change?
    after_destroy :remember_feed_change, if: :published?

    scope :published, -> { where.not(published_version_id: nil) }
    scope :recent, -> { order(created_at: :desc) }

    def comments_allowed?
      comments_enabled && V7CMS::Setting.instance.allow_comments
    end

    # rubocop:disable Naming/PredicatePrefix
    def has_unpublished_changes?
      return false unless published_version_id.present?

      title != published_version.title || content != published_version.content
    end
    # rubocop:enable Naming/PredicatePrefix

    def publish!
      version = create_workflow_version!(workflow_state: 'published')
      update!(status: 'published', published_version_id: version.id)
    end

    def unpublish!
      create_workflow_version!(workflow_state: 'unpublished')
      update!(status: 'draft', published_version_id: nil)
    end

    # Every slug this post had before a save since the last reported commit.
    # previous_changes only describes the last save, so a post renamed twice
    # before one commit would otherwise leave its first URL behind.
    #
    # The list is deliberately not cleared on rollback. after_rollback also
    # fires when a nested requires_new savepoint rolls back, and clearing then
    # would drop slugs from the part of the transaction that commits. Building
    # a path is idempotent and always reflects the committed database: a path
    # that should exist is rewritten, one that should not is removed. A slug
    # left over after a rollback can therefore only cause a redundant build
    # later, never a wrong file. This includes the slug the record currently
    # has. The list is cleared only once a commit has been reported.
    def static_stale_slugs
      (@static_stale_slugs || []).uniq
    end

    # Called by StaticSiteTracked on commit, before the change is reported to
    # the builder, so the rebuilt feeds already carry the new time. The stamp is
    # written after the commit, never inside the transaction: a rolled-back
    # change leaves it alone. The flag is kept across a rollback on purpose
    # (see static_stale_slugs): the worst case is a later, harmless stamp.
    def before_static_change_report
      return unless @feed_changed

      V7CMS::Setting.stamp_feeds_changed!
    rescue ActiveRecord::ActiveRecordError => e
      V7CMS::StaticSite.logger.warn("Could not record the feed change time: #{e.message}")
    end

    # Called by StaticSiteTracked once the commit has been reported.
    def after_static_change_reported
      forget_previous_slugs
      @feed_changed = false
    end

    # Backward compatibility
    def published?
      published_version_id.present?
    end

    # Whether a public URL can reach this post. `/posts/a/b` does not match the
    # post route and `/posts/..` is normalized away before routing. Slugs are not
    # validated, so such slugs can exist; the sitemap leaves them out.
    def addressable_slug?
      slug.present? && !slug.include?('/') && !['.', '..'].include?(slug)
    end

    private

    def remember_previous_slug
      previous = slug_before_last_save
      (@static_stale_slugs ||= []) << previous if previous
    end

    # A change the feeds show that no published version records: a post
    # published, republished or unpublished (published_version_id changes), or
    # renamed while published. A published version's own time already covers
    # a publish, but not an unpublish, a delete or a rename.
    def feed_visible_change?
      saved_change_to_published_version_id? || (saved_change_to_slug? && published?)
    end

    def remember_feed_change
      @feed_changed = true
    end

    def forget_previous_slugs
      @static_stale_slugs = nil
    end

    def generate_slug
      return if slug.present? || title.blank?

      self.slug = title.downcase
        .gsub(/[^a-z0-9\s-]/, '') # Remove non-alphanumeric chars except spaces and hyphens
        .gsub(/\s+/, '-')          # Replace spaces with hyphens
        .gsub(/-+/, '-')           # Replace multiple hyphens with single hyphen
        .strip                     # Remove leading/trailing whitespace
        .gsub(/^-|-$/, '')        # Remove leading/trailing hyphens
    end

    def version_metadata
      {
        slug: slug,
        comments_enabled: comments_enabled
      }
    end

    def should_flip_to_draft?
      !new_record? && status == 'published' && (will_save_change_to_title? || will_save_change_to_content?)
    end

    def flip_to_draft_on_content_change
      self.status = 'draft'
    end
  end
end
