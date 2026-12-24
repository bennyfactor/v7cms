# A published page version records the hero image visitors see in its metadata.
# Versions published before that was recorded have no hero_image_url key, and
# the model used to fall back to the page's live value for them, which let a
# draft hero edit go public at once. This writes the live value into each such
# version so the fallback can go. It runs on plain tables, with no callbacks,
# and does nothing for a version that already has the key.
class BackfillHeroImageUrlOnPublishedVersions < ActiveRecord::Migration[7.0]
  class MigrationPage < ActiveRecord::Base
    self.table_name = 'pages'
    self.inheritance_column = nil
  end

  class MigrationVersion < ActiveRecord::Base
    self.table_name = 'content_versions'
    self.inheritance_column = nil
  end

  def up
    MigrationPage.reset_column_information
    MigrationVersion.reset_column_information

    MigrationPage.where.not(published_version_id: nil).find_each do |page|
      version = MigrationVersion.find_by(id: page.published_version_id)
      next unless version

      metadata = parse(version.metadata)
      next if metadata.key?('hero_image_url')

      metadata['hero_image_url'] = page.hero_image_url
      MigrationVersion.where(id: version.id).update_all(metadata: metadata.to_json)
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  def parse(raw)
    return {} if raw.blank?

    parsed = JSON.parse(raw)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end
end
