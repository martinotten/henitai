# frozen_string_literal: true

# One ActiveRecord model so mutants are killed through DB-backed tests.
class Order < ApplicationRecord
  validates :quantity, numericality: { greater_than: 0 }

  scope :bulk, -> { where(quantity: 10..) }

  def total_cents
    quantity * unit_price_cents
  end

  # Deliberately not asserted by any test: the surviving mutant.
  def label
    "order of #{quantity}"
  end
end
