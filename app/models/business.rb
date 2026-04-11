# frozen_string_literal: true

class Business < ApplicationRecord
  belongs_to :address_search

  validates :name, presence: true
end
