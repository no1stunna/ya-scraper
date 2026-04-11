# frozen_string_literal: true

class CreateAddressSearches < ActiveRecord::Migration[8.1]
  def change
    create_table :address_searches do |t|
      t.string :address_query, null: false
      t.integer :status, null: false, default: 0
      t.integer :found_businesses_count, null: false, default: 0
      t.datetime :started_at
      t.datetime :finished_at
      t.text :error_message

      t.timestamps
    end

    add_index :address_searches, :status
    add_index :address_searches, :created_at
  end
end
