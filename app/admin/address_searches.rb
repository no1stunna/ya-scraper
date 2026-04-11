# frozen_string_literal: true

require "uri"

ActiveAdmin.register AddressSearch do
  menu priority: 2, label: "Поиск по адресам"

  permit_params :address_query

  action_item :run_scraping, only: :show do
    link_to "Запустить скрейпинг", run_admin_address_search_path(resource), method: :post
  end

  member_action :run, method: :post do
    AddressScrapeJob.perform_later(resource.id)
    redirect_to resource_path, notice: "Задача поставлена в очередь."
  end

  index do
    selectable_column
    id_column
    column :address_query
    column :status
    column :found_businesses_count
    column :started_at
    column :finished_at
    column :created_at
    actions defaults: true do |address_search|
      link_to "Скрейпить", run_admin_address_search_path(address_search), method: :post
    end
  end

  filter :address_query
  filter :status, as: :select, collection: AddressSearch.statuses.keys
  filter :created_at

  form do |f|
    f.inputs do
      f.input :address_query, label: "Адрес/запрос в Яндекс Картах"
    end
    f.actions
  end

  show do
    short_link = lambda do |url, fallback: "Открыть", max: 46|
      next if url.blank?

      begin
        uri = URI.parse(url)
        label = [uri.host, uri.path].join.to_s
        label = fallback if label.blank?
      rescue URI::InvalidURIError
        label = url
      end
      label = "#{label[0...max]}..." if label.length > max
      link_to label, url, target: "_blank", rel: "noreferrer", title: url
    end

    compact_text = lambda do |text, max: 60|
      value = text.to_s
      next "" if value.blank?

      value.length > max ? "#{value[0...max]}..." : value
    end

    attributes_table do
      row :id
      row :address_query
      row :status
      row :found_businesses_count
      row :started_at
      row :finished_at
      row :error_message
      row :created_at
      row :updated_at
    end

    panel "Найденные бизнесы" do
      table_for resource.businesses.order(reviews_count: :desc) do
        column("Название") { |business| compact_text.call(business.name, max: 36) }
        column :phone
        column :email
        column("Сайт") { |business| short_link.call(business.website, fallback: "Сайт") }
        column("Адрес") { |business| compact_text.call(business.address_text, max: 42) }
        column("Отзывы", &:reviews_count)
        column("Ответы", &:answered_reviews_count)
        column("Источник: создан", &:source_created_at)
        column("Источник: обновлён", &:source_updated_at)
        column("Создано", &:created_at)
        column("Обновлено", &:updated_at)
        column("Карты") { |business| short_link.call(business.maps_url, fallback: "Карты", max: 24) }
      end
    end
  end
end
