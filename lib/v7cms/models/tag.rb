module V7CMS
  class Tag < ActiveRecord::Base
    include V7CMS::StaticSiteTracked

    has_many :post_tags, class_name: 'V7CMS::PostTag', dependent: :destroy
    # The mirror of Post#tags: removing a post through this association deletes
    # the join rows without running PostTag callbacks, so the tag is touched
    # instead and its own commit is reported. posts.delete and posts = [...]
    # run after_remove; posts.clear and posts.delete_all remove in bulk without
    # it, so delete_all is extended.
    has_many :posts, through: :post_tags, class_name: 'V7CMS::Post',
                     after_remove: ->(tag, _post) { tag.touch if tag.persisted? } do
      def delete_all(*)
        tag = proxy_association.owner
        tag.transaction { super.tap { tag.touch if tag.persisted? } }
      end
    end

    validates :name, presence: true,
                     uniqueness: { case_sensitive: false },
                     length: { maximum: 100 }
    validates :slug, presence: true, uniqueness: true

    before_validation :generate_slug, on: :create

    scope :ordered, -> { order(:name) }

    def posts_count
      posts.count
    end

    private

    def generate_slug
      return if slug.present? || name.blank?

      self.slug = name.downcase
                      .gsub(/[^a-z0-9\s-]/, '')
                      .gsub(/\s+/, '-').squeeze('-')
                      .strip
                      .gsub(/^-|-$/, '')
    end
  end
end
