# frozen_string_literal: true

namespace :scrape do
  desc "Запустить скрейпинг для всех pending-задач"
  task pending: :environment do
    pending = AddressSearch.pending.recent
    puts "Найдено pending-задач: #{pending.count}"

    pending.find_each do |address_search|
      AddressScrapeJob.perform_later(address_search.id)
      puts "Поставлена задача ##{address_search.id}: #{address_search.address_query}"
    end
  end
end
