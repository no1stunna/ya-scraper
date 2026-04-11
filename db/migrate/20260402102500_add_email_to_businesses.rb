# frozen_string_literal: true

class AddEmailToBusinesses < ActiveRecord::Migration[8.1]
  def change
    add_column :businesses, :email, :string
    add_index :businesses, :email
  end
end

