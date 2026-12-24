# frozen_string_literal: true

module V7CMS
  # Reports committed changes to the static site builder. Include it in any
  # model whose data appears in built files; ChangeMap decides what to rebuild.
  module StaticSiteTracked
    extend ActiveSupport::Concern

    included do
      after_commit :report_static_site_change
    end

    private

    # A model may define before_static_change_report to record something the
    # report depends on (the feed timestamp, for one), so the rebuild it queues
    # already sees it. Like after_static_change_reported it is called from here
    # to keep the order independent of how after_commit callbacks are sequenced.
    #
    # A model may define after_static_change_reported to drop state it kept
    # for ChangeMap. Calling it from here, after the report, keeps the order
    # independent of how after_commit callbacks are sequenced.
    #
    # A record destroyed through its parent's dependent: :destroy is covered by
    # the parent's own change, so it does not trigger a rebuild of its own.
    def report_static_site_change
      return if destroyed_by_association

      before_static_change_report if respond_to?(:before_static_change_report, true)
      V7CMS::StaticSite.changed(self)
    ensure
      after_static_change_reported if respond_to?(:after_static_change_reported)
    end
  end
end
