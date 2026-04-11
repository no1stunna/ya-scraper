# frozen_string_literal: true

class BusinessResultsDeduplicator
  def self.call(results)
    new(results).call
  end

  def initialize(results)
    @results = Array(results)
  end

  def call
    grouped = {}
    @results.each do |attrs|
      key = normalized_name(attrs)
      next if key.blank?

      grouped[key] = merge_attrs(grouped[key], attrs)
    end
    grouped.values
  end

  private

  def normalized_name(attrs)
    value = attrs[:name] || attrs["name"]
    value.to_s.downcase.gsub(/\s+/, " ").strip
  end

  def merge_attrs(existing, incoming)
    return incoming if existing.nil?

    merged = existing.merge(incoming) { |key, old_v, new_v| merge_field(key, old_v, new_v) }
    merged[:reviews_count] = [existing[:reviews_count].to_i, incoming[:reviews_count].to_i].max
    merged[:answered_reviews_count] = [existing[:answered_reviews_count].to_i, incoming[:answered_reviews_count].to_i].max
    merged
  end

  def merge_field(key, old_value, new_value)
    return old_value if new_value.blank?
    return new_value if old_value.blank?
    return old_value.merge(new_value) if raw_payload?(key, old_value, new_value)

    old_value
  end

  def raw_payload?(key, old_value, new_value)
    key.to_sym == :raw_payload && old_value.is_a?(Hash) && new_value.is_a?(Hash)
  end
end

