# frozen_string_literal: true

require "fileutils"

class AddressScrapeJob < ApplicationJob
  queue_as :default

  def perform(address_search_id)
    address_search = start_search(address_search_id)
    deduped_results = scrape_and_dedupe(address_search)
    persist_results(address_search, deduped_results)
    append_debug("job_completed address_search_id=#{address_search.id} count=#{deduped_results.count}")
  rescue StandardError => e
    handle_job_error(address_search, e)
    raise
  end

  private

  def start_search(address_search_id)
    append_debug("job_start address_search_id=#{address_search_id}")
    search = AddressSearch.find(address_search_id)
    append_debug("job_found address_search_id=#{search.id} query=#{search.address_query.inspect}")
    search.update!(status: :running, started_at: Time.current, error_message: nil)
    search
  end

  def scrape_and_dedupe(address_search)
    debug = ActiveModel::Type::Boolean.new.cast(ENV.fetch("SCRAPER_DEBUG", "1"))
    append_debug("scraper_call debug=#{debug}")
    results = YandexMapsScraper.new(address_query: address_search.address_query, debug: debug).call
    append_debug("scraper_returned count=#{results.count}")
    log_dedupe(results)
  end

  def log_dedupe(results)
    deduped = BusinessResultsDeduplicator.call(results)
    append_debug("scraper_deduped_by_name before=#{results.count} after=#{deduped.count}")
    deduped
  end

  def persist_results(address_search, deduped_results)
    address_search.transaction do
      address_search.businesses.delete_all
      deduped_results.each { |attrs| address_search.businesses.create!(attrs) }
      address_search.update!(status: :completed, finished_at: Time.current, found_businesses_count: deduped_results.count)
    end
  end

  def handle_job_error(address_search, error)
    append_debug("job_error class=#{error.class} message=#{error.message}")
    return if address_search.nil?

    address_search.update(status: :failed, finished_at: Time.current, error_message: error.message)
  end

  def append_debug(message)
    dir = Rails.root.join("tmp", "scraper_debug")
    FileUtils.mkdir_p(dir)
    line = "[#{Time.current.iso8601}] [AddressScrapeJob] #{message}"
    File.open(dir.join("job.log"), "a") { |f| f.puts(line) }
  rescue StandardError
    nil
  end
end
