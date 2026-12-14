module V7CMS
  class Comment < ActiveRecord::Base
    # Anchored: the bare URI pattern also matches an http address buried in
    # something like javascript:alert(1)//http://x.
    AUTHOR_URL_FORMAT = /\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https])}\z/

    belongs_to :post, class_name: 'V7CMS::Post'

    validates :author_name, presence: true, length: { maximum: 100 }
    validates :author_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }, length: { maximum: 100 }
    # Only when the address is new or changed: a comment stored under the old,
    # looser check must still be approvable and markable as spam.
    validates :author_url, format: { with: AUTHOR_URL_FORMAT }, allow_blank: true,
                           if: :will_save_change_to_author_url?
    validates :content, presence: true, length: { maximum: 5000 }

    scope :approved, -> { where(approved: true, spam: false) }
    scope :pending, -> { where(approved: false, spam: false) }
    scope :spam, -> { where(spam: true) }

    after_save :note_public_visibility_change
    after_destroy :note_public_visibility_on_destroy
    after_commit :report_public_visibility_change
    after_rollback :forget_after_rollback

    # True when the public list (see the approved scope) shows this comment.
    def publicly_listed?
      approved && !spam
    end

    # Ids of posts this comment was listed on at any point since the last
    # reported commit, kept so the change map can rebuild them too.
    def static_stale_post_ids
      (@static_stale_post_ids || []).uniq
    end

    def self.pending_count
      pending.count
    end

    private

    # The built page of a post depends on whether it has any publicly listed
    # comment. A new unapproved comment changes nothing there, so it is not
    # reported. The flag is set inside the transaction and reported on commit.
    # Every post the comment was listed on, before or after any save, is
    # remembered, so a closed post it left in an earlier save is rebuilt too.
    def note_public_visibility_change
      was_listed = approved_before_last_save == true && spam_before_last_save == false
      moved_while_listed = saved_change_to_post_id? && (was_listed || publicly_listed?)
      @public_visibility_changed = true if was_listed != publicly_listed? || moved_while_listed
      remember_listed_post(post_id_before_last_save) if was_listed
      remember_listed_post(post_id) if publicly_listed?
    end

    def remember_listed_post(id)
      (@static_stale_post_ids ||= []) << id if id
    end

    def note_public_visibility_on_destroy
      @public_visibility_changed = true if publicly_listed?
    end

    # A comment destroyed with its post is covered by the post's own change.
    def report_public_visibility_change
      return if destroyed_by_association || !@public_visibility_changed

      V7CMS::StaticSite.changed(self)
    ensure
      forget_public_visibility_change
    end

    # after_rollback also fires when a nested requires_new savepoint rolls
    # back, and clearing then would drop what the committing part of the
    # transaction recorded. While a joinable transaction is still open the
    # state is kept: building is idempotent and follows the committed data, so
    # the worst a leftover can cause is one redundant rebuild.
    def forget_after_rollback
      forget_public_visibility_change unless self.class.connection.current_transaction.joinable?
    end

    def forget_public_visibility_change
      @public_visibility_changed = nil
      @static_stale_post_ids = nil
    end
  end
end
