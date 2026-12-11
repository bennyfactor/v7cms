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

    # A model may define after_static_change_reported to drop state it kept
    # for ChangeMap. Calling it from here, after the report, keeps the order
    # independent of how after_commit callbacks are sequenced.
    #
    # A record destroyed through its parent's dependent: :destroy is covered by
    # the parent's own change, so it does not trigger a rebuild of its own.
    def report_static_site_change
      return if destroyed_by_association

      V7CMS::StaticSite.changed(self)
    ensure
      after_static_change_reported if respond_to?(:after_static_change_reported)
    end
  end
end
