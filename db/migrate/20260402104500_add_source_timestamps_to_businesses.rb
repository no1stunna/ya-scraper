# frozen_string_literal: true

class AddSourceTimestampsToBusinesses < ActiveRecord::Migration[8.1]
  def change
    add_column :businesses, :source_created_at, :datetime
    add_column :businesses, :source_updated_at, :datetime

    add_index :businesses, :source_created_at
    add_index :businesses, :source_updated_at
  end
end

