# frozen_string_literal: true

ActiveAdmin.register Business do
  menu priority: 3, label: "Бизнесы"

  actions :index, :show

  index do
    id_column
    column :name
    column :address_search
    column :phone
    column :email
    column :reviews_count
    column :answered_reviews_count
    column :source_created_at
    column :source_updated_at
    column :created_at
    column :updated_at
    actions
  end

  filter :name
  filter :address_search
  filter :reviews_count
  filter :answered_reviews_count
  filter :source_created_at
  filter :source_updated_at
  filter :created_at

  show do
    attributes_table do
      row :id
      row :address_search
      row :name
      row :phone
      row :email
      row :website do |business|
        if business.website.present?
          link_to business.website, business.website, target: "_blank", rel: "noreferrer"
        end
      end
      row :maps_url do |business|
        if business.maps_url.present?
          link_to business.maps_url, business.maps_url, target: "_blank", rel: "noreferrer"
        end
      end
      row :address_text
      row :reviews_count
      row :answered_reviews_count
      row :source_created_at
      row :source_updated_at
      row :raw_payload
      row :created_at
      row :updated_at
    end
  end
end
