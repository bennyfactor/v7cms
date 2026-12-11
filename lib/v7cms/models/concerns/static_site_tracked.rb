# frozen_string_literal: true

module V7CMS
  # Reports committed changes to the static site builder. Include it in any
  # model whose data appears in built files; ChangeMap decides what to rebuild.
  module StaticSiteTracked
    extend ActiveSupport::Concern

    included do
      after_commit { V7CMS::StaticSite.changed(self) }
    end
  end
end
