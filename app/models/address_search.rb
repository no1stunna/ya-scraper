# frozen_string_literal: true

class AddressSearch < ApplicationRecord
  enum :status, { pending: 0, running: 1, completed: 2, failed: 3 }, default: :pending

  has_many :businesses, dependent: :delete_all

  validates :address_query, presence: true

  scope :recent, -> { order(created_at: :desc) }

  def to_s
    "#{address_query} (##{id})"
  end
end
