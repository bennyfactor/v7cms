class AddFocalPointToAssets < ActiveRecord::Migration[7.0]
  def change
    add_column :assets, :focal_x, :float
    add_column :assets, :focal_y, :float
  end
end
