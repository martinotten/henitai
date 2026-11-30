# frozen_string_literal: true

require "test_helper"

class OrderTest < ActiveSupport::TestCase
  test "total multiplies quantity by unit price" do
    assert_equal 600, Order.create!(quantity: 3, unit_price_cents: 200).total_cents
  end

  test "quantity must be positive" do
    assert_not Order.new(quantity: 0, unit_price_cents: 1).valid?
    assert_predicate Order.new(quantity: 1, unit_price_cents: 1), :valid?
  end

  test "bulk includes orders of ten and more" do
    Order.create!(quantity: 9, unit_price_cents: 1)
    ten = Order.create!(quantity: 10, unit_price_cents: 1)

    assert_equal [ten], Order.bulk.to_a
  end

  test "label is present" do
    assert Order.new(quantity: 2, unit_price_cents: 1).label
  end

  test "each worker slot uses its own database" do
    slot = ENV.fetch("HENITAI_WORKER_SLOT", "0")
    database = ActiveRecord::Base.connection_db_config.database

    assert_match(/test_#{slot}(\.sqlite3)?\z/, database)
  end
end
