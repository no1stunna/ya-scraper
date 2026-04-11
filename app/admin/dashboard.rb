# frozen_string_literal: true

ActiveAdmin.register_page "Dashboard" do
  menu priority: 1, label: proc { I18n.t("active_admin.dashboard") }

  content title: proc { I18n.t("active_admin.dashboard") } do
    panel "Статистика скрейпинга" do
      ul do
        li "Всего задач: #{AddressSearch.count}"
        li "Выполнено: #{AddressSearch.completed.count}"
        li "С ошибкой: #{AddressSearch.failed.count}"
        li "Собрано бизнесов: #{Business.count}"
      end
    end

    panel "Последние задачи" do
      table_for AddressSearch.recent.limit(10) do
        column(:id) { |search| link_to search.id, admin_address_search_path(search) }
        column :address_query
        column :status
        column :found_businesses_count
        column :created_at
      end
    end
  end
end
