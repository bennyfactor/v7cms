module V7CMS
  class Comment < ActiveRecord::Base
    belongs_to :post, class_name: 'V7CMS::Post'

    validates :author_name, presence: true, length: { maximum: 100 }
    validates :author_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }, length: { maximum: 100 }
    validates :author_url, format: { with: URI::DEFAULT_PARSER.make_regexp(['http', 'https']) }, allow_blank: true
    validates :content, presence: true, length: { maximum: 5000 }

    scope :approved, -> { where(approved: true, spam: false) }
    scope :pending, -> { where(approved: false, spam: false) }
    scope :spam, -> { where(spam: true) }

    after_save :note_public_visibility_change
    after_destroy :note_public_visibility_on_destroy
    after_commit :report_public_visibility_change
    after_rollback :forget_public_visibility_change

    # True when the public list (see the approved scope) shows this comment.
    def publicly_listed?
      approved && !spam
    end

    def self.pending_count
      pending.count
    end

    private

    # The built page of a post depends on whether it has any publicly listed
    # comment. A new unapproved comment changes nothing there, so it is not
    # reported. The flag is set inside the transaction and reported on commit.
    def note_public_visibility_change
      was_listed = approved_before_last_save == true && spam_before_last_save == false
      @public_visibility_changed = true if was_listed != publicly_listed?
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

    def forget_public_visibility_change
      @public_visibility_changed = nil
    end
  end
end
