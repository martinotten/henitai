# frozen_string_literal: true

ActiveRecord::Schema[8.0].define(version: 20_261_130_000_000) do
  create_table "orders", force: :cascade do |t|
    t.integer "quantity", null: false
    t.integer "unit_price_cents", null: false
  end
end
