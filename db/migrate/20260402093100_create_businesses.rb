# frozen_string_literal: true

class CreateBusinesses < ActiveRecord::Migration[8.1]
  def change
    create_table :businesses do |t|
      t.references :address_search, null: false, foreign_key: true
      t.string :name, null: false
      t.string :phone
      t.string :website
      t.string :maps_url
      t.string :address_text
      t.integer :reviews_count, null: false, default: 0
      t.integer :answered_reviews_count, null: false, default: 0
      t.json :raw_payload

      t.timestamps
    end

    add_index :businesses, :name
    add_index :businesses, :reviews_count
  end
end
