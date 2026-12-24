class AddFeedsChangedAtToSettings < ActiveRecord::Migration[7.0]
  def change
    add_column :settings, :feeds_changed_at, :datetime
  end
end
