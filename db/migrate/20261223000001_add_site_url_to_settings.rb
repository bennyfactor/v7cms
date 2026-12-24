class AddSiteUrlToSettings < ActiveRecord::Migration[7.0]
  def change
    add_column :settings, :site_url, :string, limit: 200, default: ''
  end
end
