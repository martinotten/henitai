# frozen_string_literal: true

require "rails_helper"

RSpec.describe Order do
  it "totals quantity times unit price" do
    expect(described_class.create!(quantity: 3, unit_price_cents: 200).total_cents).to eq(600)
  end

  it "rejects a zero quantity" do
    expect(described_class.new(quantity: 0, unit_price_cents: 1)).not_to be_valid
  end

  it "accepts a positive quantity" do
    expect(described_class.new(quantity: 1, unit_price_cents: 1)).to be_valid
  end

  it "scopes bulk orders to ten and more" do
    described_class.create!(quantity: 9, unit_price_cents: 1)
    ten = described_class.create!(quantity: 10, unit_price_cents: 1)

    expect(described_class.bulk.to_a).to eq([ten])
  end

  it "has a label" do
    expect(described_class.new(quantity: 2, unit_price_cents: 1).label).to be_truthy
  end

  it "uses the database of its worker slot" do
    slot = ENV.fetch("HENITAI_WORKER_SLOT", "0")

    expect(ActiveRecord::Base.connection_db_config.database).to match(/test_#{slot}(\.sqlite3)?\z/)
  end
end
