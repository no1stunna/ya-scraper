# frozen_string_literal: true

require "cgi"
require "fileutils"
require "json"
require "securerandom"
require "uri"

class YandexMapsScraper
  SEARCH_HOST = "https://yandex.ru/maps"
  CARD_SELECTOR = '[class*="search-business-snippet-view"]'.freeze
  STATE_VIEW_SELECTOR = %r{<script[^>]*class="state-view"[^>]*>(.*?)</script>}m
  STATE_MARKERS = ["window.__PRELOADED_STATE__", "window.__INITIAL_STATE__"].freeze
  ANSWERED_REVIEW_PATTERNS = [
    /"answeredReviewsCount"\s*:\s*(\d+)/i,
    /"answersCount"\s*:\s*(\d+)/i,
    /"ownerAnswersCount"\s*:\s*(\d+)/i,
    /"reviewResponsesCount"\s*:\s*(\d+)/i,
    /(\d+)\s*ответ(?:а|ов)?[^0-9]{0,25}(?:на\s+)?отзыв/i,
    /(?:на\s+)?отзыв[^0-9]{0,25}(\d+)\s*ответ(?:а|ов)?/i,
    /(\d+)\s*responses?\s*(?:to|on)?\s*reviews?/i
  ].freeze

  def initialize(address_query:, limit: 20, debug: false)
    @address_query = address_query.to_s.strip
    @limit = limit
    @debug = debug
  end

  def call
    return [] if @address_query.blank?

    with_browser { |page| scrape_with_fallback(page) }
  rescue StandardError => e
    handle_fatal_error(e)
  end

  private

  def scrape_with_fallback(page)
    primary = scrape_query(page, @address_query, "primary")
    return primary if primary.present?

    fallback_query = "#{@address_query} организации"
    debug_log("retry_with_business_intent query=#{fallback_query.inspect}")
    scrape_query(page, fallback_query, "secondary")
  end

  def with_browser
    browser = Ferrum::Browser.new(headless: true, timeout: 35, browser_options: browser_options)
    page = browser.create_page
    page.headers.set("User-Agent" => user_agent)
    yield(page)
  ensure
    browser&.quit
  end

  def browser_options
    { "no-sandbox": nil, "disable-dev-shm-usage": nil }
  end

  def scrape_query(page, query, tag)
    url = search_url(query)
    debug_log("#{tag} start query=#{query.inspect} limit=#{@limit} url=#{url}")
    html, cards = fetch_page(page, url)
    results = build_results(page, html, cards, tag)
    log_scrape_summary(tag, html, cards, results)
    dump_debug_artifacts_if_needed(html, cards, results, query, url, tag)
    results[:total]
  end

  def fetch_page(page, url)
    page.goto(url)
    page.network.wait_for_idle
    sleep 2
    [page.body, page.css(CARD_SELECTOR).first(@limit)]
  end

  def build_results(page, html, cards, tag)
    from_cards = cards.filter_map { |card| parse_card(card) }
    from_state = parse_businesses_from_state(html)
    merged = merge_and_dedupe(from_cards, from_state)
    total = merged.first(@limit)
    enrich_answered_reviews_counts!(page, total, tag)
    enrich_missing_emails!(page, total, tag)
    { cards: from_cards, state: from_state, merged: merged, total: total }
  end

  def log_scrape_summary(tag, html, cards, results)
    debug_log(
      "#{tag} selector_cards=#{cards.count} parsed_from_cards=#{results[:cards].count} " \
      "parsed_from_state=#{results[:state].count} merged=#{results[:merged].count} " \
      "total=#{results[:total].count} captcha=#{captcha_page?(html)}"
    )
  end

  def dump_debug_artifacts_if_needed(html, cards, results, query, url, tag)
    return unless should_dump_debug?(results)

    dump_debug_artifacts(**debug_dump_args(html, cards, results, query, url, tag))
  end

  def should_dump_debug?(results)
    @debug || results[:total].empty?
  end

  def debug_dump_args(html, cards, results, query, url, tag)
    {
      html: html, cards_count: cards.count, from_cards_count: results[:cards].count,
      from_state_count: results[:state].count, total_count: results[:total].count,
      query: query, url: url, tag: tag
    }
  end

  def parse_card(card)
    name = card_name(card)
    return if name.blank?

    reviews_text = collect_reviews_text(card)
    build_dom_business(card, name, reviews_text)
  rescue Ferrum::NodeNotFoundError
    nil
  end

  def build_dom_business(card, name, reviews_text)
    dom_contacts = build_dom_contacts(card)
    dom_metrics = build_dom_metrics(card, reviews_text)
    dom_metadata = build_dom_metadata(card, reviews_text)
    { name: name, **dom_contacts, **dom_metrics, **dom_metadata }
  end

  def build_dom_contacts(card)
    { phone: detect_phone(card), email: detect_email(card), website: detect_website(card), maps_url: detect_maps_url(card) }
  end

  def build_dom_metrics(card, reviews_text)
    {
      address_text: text_for(card, '[class*="search-business-snippet-view__address"]'),
      reviews_count: parse_first_number(reviews_text),
      answered_reviews_count: parse_answered_reviews_count([reviews_text, card.text].join(" "))
    }
  end

  def build_dom_metadata(card, reviews_text)
    { source_created_at: nil, source_updated_at: nil, raw_payload: { source: "dom", scraped_text: card.text, reviews_text: reviews_text } }
  end

  def parse_businesses_from_state(html)
    state = extract_state(html)
    return [] if state.blank?

    log_state_types(state)
    dedupe_state_items(collect_business_items(state))
  rescue StandardError => e
    handle_state_parse_error(e)
  end

  def handle_state_parse_error(error)
    kind = error.is_a?(JSON::ParserError) ? "json" : "generic"
    log_state_parse_error(kind, error)
    []
  end

  def log_state_types(state)
    items = collect_typed_items(state)
    stats = items.each_with_object(Hash.new(0)) { |item, acc| acc[item["type"].to_s] += 1 }
    debug_log("state typed_items=#{items.count} types=#{stats.sort_by { |_, v| -v }.to_h}")
  end

  def log_state_parse_error(kind, error)
    message = kind == "json" ? "preloaded_state json parse error" : "preloaded_state parse error"
    debug_log("#{message}: #{error.class}: #{error.message}")
  end

  def extract_state(html)
    extract_state_view_json(html).presence || extract_state_by_marker(html)
  end

  def extract_state_view_json(html)
    payload = state_view_payload(html)
    return nil if payload.blank?

    debug_log("state-view script found, payload_size=#{payload.bytesize}")
    JSON.parse(payload)
  rescue JSON::ParserError => e
    debug_log("state-view json parse error: #{e.message}")
    nil
  end

  def state_view_payload(html)
    match = html.match(STATE_VIEW_SELECTOR)
    match.nil? ? nil : match[1].to_s.strip
  end

  def extract_state_by_marker(html)
    STATE_MARKERS.each do |marker|
      parsed = parse_marker_json(html, marker)
      return parsed if parsed.present?
    end
    debug_log("preloaded_state marker not found")
    nil
  end

  def parse_marker_json(html, marker)
    blob = marker_json_blob(html, marker)
    return nil if blob.blank?

    debug_log("preloaded_state marker found: #{marker}")
    JSON.parse(blob)
  end

  def marker_json_blob(html, marker)
    assignment_index = html.index("#{marker}=")
    return nil if assignment_index.nil?

    json_start = html.index("{", assignment_index)
    json_start.nil? ? nil : extract_balanced_json(html, json_start)
  end

  def extract_balanced_json(text, start_index)
    depth, in_string, escaped = 0, false, false
    (start_index...text.length).each do |i|
      in_string, escaped = next_json_state(text[i], in_string, escaped)
      next if in_string || escaped
      depth = next_json_depth(text[i], depth)
      return text[start_index..i] if depth.zero?
    end
    nil
  end

  def next_json_depth(char, depth)
    return depth + 1 if char == "{"
    return depth - 1 if char == "}"

    depth
  end

  def next_json_state(char, in_string, escaped)
    return [true, false] if in_string && escaped
    return [true, true] if in_string && char == "\\"
    return [false, false] if in_string && char == '"'
    return [true, false] if !in_string && char == '"'

    [in_string, false]
  end

  def collect_business_items(node, acc = [])
    return acc unless node.is_a?(Hash) || node.is_a?(Array)

    node.is_a?(Hash) ? collect_from_hash(node, acc, :business) : collect_from_array(node, acc, :business)
    acc
  end

  def collect_typed_items(node, acc = [])
    return acc unless node.is_a?(Hash) || node.is_a?(Array)

    node.is_a?(Hash) ? collect_from_hash(node, acc, :typed) : collect_from_array(node, acc, :typed)
    acc
  end

  def collect_from_hash(hash, acc, mode)
    push_collected_item(hash, acc, mode)
    hash.each_value { |value| mode == :business ? collect_business_items(value, acc) : collect_typed_items(value, acc) }
  end

  def collect_from_array(array, acc, mode)
    array.each { |value| mode == :business ? collect_business_items(value, acc) : collect_typed_items(value, acc) }
  end

  def push_collected_item(hash, acc, mode)
    acc << hash if mode == :business && business_item?(hash)
    acc << hash if mode == :typed && hash["type"].is_a?(String)
  end

  def business_item?(hash)
    hash["type"] == "business" && (hash["title"].present? || hash["shortTitle"].present?)
  end

  def dedupe_state_items(items)
    seen = {}
    items.each_with_object([]) do |item, acc|
      key = [item["id"], item["title"], item["address"], item["fullAddress"]].compact.join("|")
      next if key.blank? || seen[key]

      seen[key] = true
      normalized = normalize_state_business(item)
      acc << normalized if normalized.present?
    end
  end

  def normalize_state_business(item)
    name = item["title"].presence || item["shortTitle"].presence
    return nil if name.blank?

    reviews_count = extract_reviews_count(item)
    contacts = build_state_contacts(item)
    metrics = build_state_metrics(item, reviews_count)
    { name: name, **contacts, **metrics, raw_payload: build_state_raw_payload(item) }
  end

  def extract_reviews_count(item)
    item.dig("ratingData", "reviewCount") || item.dig("ratingData", "ratingCount") || 0
  end

  def build_state_contacts(item)
    {
      phone: extract_phone(item), email: extract_email(item), website: extract_website(item),
      maps_url: extract_maps_url(item), address_text: extract_address(item)
    }
  end

  def build_state_metrics(item, reviews_count)
    {
      reviews_count: reviews_count.to_i,
      answered_reviews_count: infer_answered_reviews_count(item, reviews_count.to_i),
      source_created_at: parse_time(item.dig("topObjects", "relevance", "lastUploadTime")),
      source_updated_at: parse_time(item.dig("topObjects", "relevance", "lastUpdateTime"))
    }
  end

  def build_state_raw_payload(item)
    { source: "preloaded_state", id: item["id"], uri: item["uri"], status: item["status"] }
  end

  def extract_address(item)
    item["fullAddress"].presence || item["address"].presence || format_composite_address(item["compositeAddress"])
  end

  def extract_phone(item)
    phone_item = item["phones"].is_a?(Array) ? item["phones"].first : nil
    return normalize_phone(phone_value(phone_item)) if phone_item.present?

    extract_phone_from_text(item.to_s)
  end

  def phone_value(phone_item)
    phone_item["value"].presence || phone_item["number"].presence
  end

  def extract_email(item)
    email_item = item["emails"].is_a?(Array) ? item["emails"].first : nil
    return extract_email_value(email_item) if email_item.present?

    extract_email_from_text(item.to_s)
  end

  def extract_email_value(email_item)
    return email_item["value"] if email_item.is_a?(Hash) && email_item["value"].present?
    return email_item if email_item.is_a?(String) && email_item.present?

    nil
  end

  def extract_website(item)
    urls = item["urls"]
    urls.is_a?(Array) && urls.any? ? urls.first : nil
  end

  def extract_maps_url(item)
    oid = item["uri"].to_s[/oid=(\d+)/, 1]
    oid.present? ? "#{SEARCH_HOST}/org/#{oid}/" : nil
  end

  def format_composite_address(value)
    return nil unless value.is_a?(Hash) && value.any?

    %w[country area locality street house].filter_map { |key| value[key].presence }.join(", ").presence
  end

  def merge_and_dedupe(*collections)
    seen = {}
    collections.flatten.compact.each_with_object([]) do |item, acc|
      key = result_key(item)
      next if key.blank? || seen[key]

      seen[key] = true
      acc << item
    end
  end

  def result_key(item)
    raw = item[:raw_payload] || {}
    map_key = item[:maps_url].presence
    id_key = raw[:id].presence || raw["id"].presence
    fallback = [item[:name], item[:address_text], item[:phone]].map { |v| normalize_name(v) }.join("|")
    [map_key, id_key, fallback].find(&:present?)
  end

  def normalize_name(value)
    value.to_s.downcase.gsub(/\s+/, " ").strip
  end

  def enrich_answered_reviews_counts!(page, results, tag)
    return if results.blank?

    results.each_with_index { |result, index| enrich_result_answer_count(page, result, index, tag) }
  end

  def enrich_missing_emails!(page, results, tag)
    return if results.blank?

    results.each_with_index { |result, index| enrich_result_email(page, result, index, tag) }
  end

  def enrich_result_answer_count(page, result, index, tag)
    return log_enrich_skipped(tag, index, :answered_reviews, result, "already_present_or_no_maps_url") unless should_enrich_answer_count?(result)
    debug_log("#{tag} answered_reviews_enrich_attempt index=#{index} name=#{result[:name].inspect} maps_url=#{result[:maps_url]}")
    extracted = extract_answered_reviews_from_html(fetch_org_html(page, result[:maps_url]))
    return log_enrich_skipped(tag, index, :answered_reviews, result, "not_found_or_zero") unless extracted.positive?
    apply_answered_reviews_enrichment(result, extracted)
    log_answered_reviews_enriched(tag, index, result, extracted)
  rescue StandardError => e
    log_enrich_error(tag, index, :answered_reviews, result[:maps_url], e)
  end

  def enrich_result_email(page, result, index, tag)
    return log_enrich_skipped(tag, index, :email, result, "already_present_or_no_maps_url") unless should_enrich_email?(result)
    debug_log("#{tag} email_enrich_attempt index=#{index} name=#{result[:name].inspect} maps_url=#{result[:maps_url]}")

    html = fetch_org_html(page, result[:maps_url])
    extracted = extract_email_from_html(html)
    return log_enrich_skipped(tag, index, :email, result, "not_found") if extracted.blank?

    result[:email] = extracted
    enrich_result_payload(result, email_source: "org_page_html")
    debug_log("#{tag} email_enriched index=#{index} name=#{result[:name].inspect} email=#{extracted}")
  rescue StandardError => e
    log_enrich_error(tag, index, :email, result[:maps_url], e)
  end

  def apply_answered_reviews_enrichment(result, extracted)
    result[:answered_reviews_count] = extracted
    enrich_result_payload(result, answered_reviews_source: "org_page_html")
  end

  def log_answered_reviews_enriched(tag, index, result, extracted)
    debug_log("#{tag} answered_reviews_enriched index=#{index} name=#{result[:name].inspect} count=#{extracted}")
  end

  def should_enrich_answer_count?(result)
    result[:answered_reviews_count].to_i.zero? && result[:maps_url].present?
  end

  def should_enrich_email?(result)
    result[:email].blank? && result[:maps_url].present?
  end

  def fetch_org_html(page, maps_url)
    page.goto(maps_url)
    page.network.wait_for_idle
    sleep 0.8
    page.body
  end

  def enrich_result_payload(result, **attrs)
    payload = result[:raw_payload] || {}
    result[:raw_payload] = payload.merge(attrs)
  end

  def log_enrich_skipped(tag, index, field, result, reason)
    debug_log("#{tag} #{field}_enrich_skipped index=#{index} name=#{result[:name].inspect} reason=#{reason}")
  end

  def log_enrich_error(tag, index, field, url, error)
    debug_log("#{tag} #{field}_enrich_failed index=#{index} url=#{url} error=#{error.class}: #{error.message}")
  end

  def infer_answered_reviews_count(item, reviews_count)
    candidates = []
    deep_collect_answered_counts(item, candidates)
    return 0 if candidates.empty?

    bounded = candidates.select { |value| value.between?(0, reviews_count) }
    (bounded.presence || candidates).max.to_i
  end

  def deep_collect_answered_counts(node, out)
    return unless node.is_a?(Hash) || node.is_a?(Array)

    node.is_a?(Hash) ? collect_answer_counts_from_hash(node, out) : node.each { |value| deep_collect_answered_counts(value, out) }
  end

  def collect_answer_counts_from_hash(hash, out)
    hash.each do |key, value|
      push_answer_count(key, value, out)
      deep_collect_answered_counts(value, out)
    end
  end

  def push_answer_count(key, value, out)
    key_s = key.to_s
    return unless key_s.match?(/(answer|response|reply)/i) && key_s.match?(/(count|total|num|reviews?)/i)

    parsed = integer_or_nil(value)
    out << parsed if parsed
  end

  def integer_or_nil(value)
    return value if value.is_a?(Integer)
    return value.to_i if value.is_a?(String) && value.match?(/\A\d+\z/)

    nil
  end

  def extract_answered_reviews_from_html(html)
    state_value = extract_answered_reviews_from_state(html)
    return state_value if state_value.positive?

    matches = ANSWERED_REVIEW_PATTERNS.filter_map { |pattern| html[pattern, 1]&.to_i }
    matches.select(&:positive?).max.to_i
  end

  def extract_answered_reviews_from_state(html)
    state = extract_state(html)
    return 0 if state.blank?

    reviews = collect_review_entries(state)
    return 0 if reviews.empty?

    answered = reviews.count { |review| review_business_comment_present?(review) }
    debug_log("org_state_reviews total=#{reviews.count} answered=#{answered}")
    answered
  rescue StandardError => e
    debug_log("extract_answered_reviews_from_state_failed error=#{e.class}: #{e.message}")
    0
  end

  def collect_review_entries(node, out = [])
    return out unless node.is_a?(Hash) || node.is_a?(Array)

    if node.is_a?(Hash)
      append_reviews_from_hash(node, out)
      node.each_value { |value| collect_review_entries(value, out) }
    else
      node.each { |value| collect_review_entries(value, out) }
    end

    out
  end

  def append_reviews_from_hash(hash, out)
    review_results = hash["reviewResults"]
    reviews = review_results.is_a?(Hash) ? review_results["reviews"] : nil
    out.concat(reviews) if reviews.is_a?(Array)
  end

  def review_business_comment_present?(review)
    return false unless review.is_a?(Hash)

    value = review["businessComment"] || review["business_comment"] || review["ownerComment"] || review["owner_comment"]
    return value.present? && !blank_comment_object?(value) unless value.is_a?(String)

    value.strip.present?
  end

  def blank_comment_object?(value)
    return false unless value.is_a?(Hash)

    text = value["text"] || value["comment"] || value["body"]
    text.blank?
  end

  def parse_answered_reviews_count(value)
    return 0 if value.blank?

    matched = value.match(/(\d+)\s*(?:ответ|response)/i)
    return matched[1].to_i if matched

    numbers = value.scan(/\d+/).map(&:to_i)
    numbers.length > 1 ? numbers[1] : 0
  end

  def collect_reviews_text(card)
    selectors = [
      '[class*="business-rating-badge-view__rating-text"]',
      '[class*="search-business-snippet-view__review-count"]',
      '[class*="search-business-snippet-view__rating"]'
    ]
    selectors.filter_map { |selector| text_for(card, selector) }.join(" ")
  end

  def card_name(card)
    selectors = [
      '[class*="search-business-snippet-view__title"]',
      '[class*="search-business-snippet-view__title"] a',
      '[class*="search-business-snippet-view__title"] span',
      'a[aria-label]'
    ]
    selectors.each { |selector| (value = text_for(card, selector)) && (return value) }
    nil
  end

  def detect_phone(card)
    href = attribute_for(card, 'a[href^="tel:"]', "href")
    return normalize_phone(href.delete_prefix("tel:")) if href.present?

    extract_phone_from_text(card.text)
  end

  def detect_email(card)
    href = attribute_for(card, 'a[href^="mailto:"]', "href")
    return href.delete_prefix("mailto:").strip if href.present?

    extract_email_from_text(card.text)
  end

  def detect_website(card)
    attribute_for(card, 'a[href^="http"]', "href") || attribute_for(card, 'a[target="_blank"]', "href")
  end

  def detect_maps_url(card)
    relative = attribute_for(card, 'a[href*="/org/"]', "href") || attribute_for(card, 'a[href*="oid="]', "href")
    return nil if relative.blank?

    URI.join("#{SEARCH_HOST}/", relative).to_s
  rescue URI::InvalidURIError
    relative
  end

  def text_for(card, selector)
    card.at_css(selector)&.text&.strip
  end

  def attribute_for(card, selector, attr_name)
    node = card.at_css(selector)
    node&.attribute(attr_name).to_s.strip.presence
  end

  def parse_first_number(value)
    value.to_s.scan(/\d+/).first.to_i
  end

  def extract_phone_from_text(text)
    return nil if text.blank?

    candidate = text.scan(/(?:\+?\d[\d\s\-\(\)]{8,}\d)/).max_by(&:length)
    normalize_phone(candidate)
  end

  def normalize_phone(value)
    return nil if value.blank?

    value.gsub(/[^\d+]/, "").presence
  end

  def extract_email_from_text(text)
    text.to_s[/[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}/i]
  end

  def extract_email_from_html(html)
    return if html.blank?

    state_email = extract_email_from_state(html)
    return state_email if state_email.present?

    mailto = html[/mailto:([^"'\\s>]+)/i, 1]
    return CGI.unescapeHTML(mailto.to_s).strip if mailto.present?

    extract_email_from_text(CGI.unescapeHTML(html))
  end

  def extract_email_from_state(html)
    state = extract_state(html)
    return nil if state.blank?

    candidates = []
    collect_email_candidates(state, candidates)
    extracted = candidates.filter_map { |value| extract_email_from_text(value.to_s) }.first
    debug_log("org_state_email_candidates count=#{candidates.count} found=#{extracted.present?}")
    extracted
  rescue StandardError => e
    debug_log("extract_email_from_state_failed error=#{e.class}: #{e.message}")
    nil
  end

  def collect_email_candidates(node, out)
    return unless node.is_a?(Hash) || node.is_a?(Array)

    if node.is_a?(Hash)
      collect_email_candidates_from_hash(node, out)
    else
      node.each { |value| collect_email_candidates(value, out) }
    end
  end

  def collect_email_candidates_from_hash(hash, out)
    hash.each do |key, value|
      key_s = key.to_s.downcase
      out.concat(email_candidates_from_value(value)) if key_s.include?("email") || key_s == "contacts" || key_s == "emails"
      collect_email_candidates(value, out)
    end
  end

  def email_candidates_from_value(value)
    return [value] if value.is_a?(String)
    return value.flat_map { |entry| email_candidates_from_value(entry) } if value.is_a?(Array)
    return value.values.flat_map { |entry| email_candidates_from_value(entry) } if value.is_a?(Hash)

    []
  end

  def parse_time(value)
    value.present? ? Time.zone.parse(value.to_s) : nil
  rescue ArgumentError
    nil
  end

  def search_url(query = @address_query)
    "#{SEARCH_HOST}/?text=#{CGI.escape(query.to_s)}"
  end

  def captcha_page?(html)
    html.include?("showcaptcha") || html.include?("smartcaptcha") || html.include?("form__key")
  end

  def dump_debug_artifacts(html:, cards_count:, from_cards_count:, from_state_count:, total_count:, query:, url:, tag:)
    base = "#{Time.current.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(4)}"
    html_path, meta_path = debug_paths(base)
    write_debug_files(html_path, meta_path, html, debug_meta(cards_count, from_cards_count, from_state_count, total_count, query, url, tag, html))
    debug_log("debug_dump html=#{html_path} meta=#{meta_path}")
  rescue StandardError => e
    debug_log("debug_dump failed: #{e.class}: #{e.message}")
  end

  def debug_paths(base)
    dir = debug_dir
    [dir.join("#{base}.html"), dir.join("#{base}.json")]
  end

  def write_debug_files(html_path, meta_path, html, meta)
    File.write(html_path, html)
    File.write(meta_path, JSON.pretty_generate(meta))
  end

  def debug_meta(cards_count, from_cards_count, from_state_count, total_count, query, url, tag, html)
    base = debug_counts_meta(cards_count, from_cards_count, from_state_count, total_count)
    base.merge(query: query, search_url: url, tag: tag, captcha: captcha_page?(html), timestamp: Time.current.iso8601)
  end

  def debug_counts_meta(cards_count, from_cards_count, from_state_count, total_count)
    { cards_count: cards_count, from_cards_count: from_cards_count, from_state_count: from_state_count, total_count: total_count }
  end

  def handle_fatal_error(error)
    debug_log("fatal error: #{error.class}: #{error.message}")
    dump_debug_exception(error)
    raise
  end

  def dump_debug_exception(error)
    path = debug_dir.join("last_error.json")
    File.write(path, JSON.pretty_generate(exception_payload(error)))
    debug_log("error_dump file=#{path}")
  rescue StandardError => e
    debug_log("error_dump failed: #{e.class}: #{e.message}")
  end

  def exception_payload(error)
    {
      query: @address_query, search_url: search_url(@address_query), error_class: error.class.name,
      error_message: error.message, backtrace: Array(error.backtrace).first(25), timestamp: Time.current.iso8601
    }
  end

  def debug_log(message)
    line = "[#{Time.current.iso8601}] [YandexMapsScraper] #{message}"
    Rails.logger.info(line) if @debug
    File.open(debug_dir.join("scraper.log"), "a") { |file| file.puts(line) }
  rescue StandardError
    nil
  end

  def debug_dir
    dir = Rails.root.join("tmp", "scraper_debug")
    FileUtils.mkdir_p(dir)
    dir
  end

  def user_agent
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " \
      "(KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36"
  end
end
