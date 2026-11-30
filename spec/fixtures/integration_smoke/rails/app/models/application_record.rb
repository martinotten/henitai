# frozen_string_literal: true

# Abstract base class of all models.
class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class
end
