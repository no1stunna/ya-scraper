# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_04_02_104500) do
  create_table "active_admin_comments", force: :cascade do |t|
    t.integer "author_id"
    t.string "author_type"
    t.text "body"
    t.datetime "created_at", null: false
    t.string "namespace"
    t.integer "resource_id"
    t.string "resource_type"
    t.datetime "updated_at", null: false
    t.index ["author_type", "author_id"], name: "index_active_admin_comments_on_author"
    t.index ["namespace"], name: "index_active_admin_comments_on_namespace"
    t.index ["resource_type", "resource_id"], name: "index_active_admin_comments_on_resource"
  end

  create_table "address_searches", force: :cascade do |t|
    t.string "address_query", null: false
    t.datetime "created_at", null: false
    t.text "error_message"
    t.datetime "finished_at"
    t.integer "found_businesses_count", default: 0, null: false
    t.datetime "started_at"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_address_searches_on_created_at"
    t.index ["status"], name: "index_address_searches_on_status"
  end

  create_table "admin_users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_admin_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_admin_users_on_reset_password_token", unique: true
  end

  create_table "businesses", force: :cascade do |t|
    t.integer "address_search_id", null: false
    t.string "address_text"
    t.integer "answered_reviews_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.string "email"
    t.string "maps_url"
    t.string "name", null: false
    t.string "phone"
    t.json "raw_payload"
    t.integer "reviews_count", default: 0, null: false
    t.datetime "source_created_at"
    t.datetime "source_updated_at"
    t.datetime "updated_at", null: false
    t.string "website"
    t.index ["address_search_id"], name: "index_businesses_on_address_search_id"
    t.index ["email"], name: "index_businesses_on_email"
    t.index ["name"], name: "index_businesses_on_name"
    t.index ["reviews_count"], name: "index_businesses_on_reviews_count"
    t.index ["source_created_at"], name: "index_businesses_on_source_created_at"
    t.index ["source_updated_at"], name: "index_businesses_on_source_updated_at"
  end

  add_foreign_key "businesses", "address_searches"
end
