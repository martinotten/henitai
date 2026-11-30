# frozen_string_literal: true

require "spec_helper"
require "henitai/integration/slot_database_reconnect"

# ActiveRecord and Rails are not dependencies of henitai, so they are plain
# doubles standing in for the constants.
# rubocop:disable RSpec/VerifiedDoubles
RSpec.describe Henitai::Integration::SlotDatabaseReconnect, :aggregate_failures do
  subject(:reconnect) { described_class.new }

  let(:base) { double("ActiveRecord::Base", :configurations= => nil, establish_connection: nil) }
  let(:config) { { "test" => { "database" => "db/test_1.sqlite3" } } }
  let(:rails) { double("Rails", application: double("application", config: double(database_configuration: config))) }

  it "re-resolves the database configuration and reconnects with it" do
    stub_const("ActiveRecord::Base", base)
    stub_const("Rails", rails)

    reconnect.call

    expect(base).to have_received(:configurations=).with(config).ordered
    expect(base).to have_received(:establish_connection).ordered
  end

  it "does nothing without ActiveRecord" do
    hide_const("ActiveRecord")
    stub_const("Rails", rails)

    expect { reconnect.call }.not_to raise_error
  end

  it "does nothing without a Rails application" do
    stub_const("ActiveRecord::Base", base)
    stub_const("Rails", double("Rails", application: nil))

    reconnect.call

    expect(base).not_to have_received(:establish_connection)
  end

  it "does nothing outside Rails" do
    stub_const("ActiveRecord::Base", base)
    hide_const("Rails")

    reconnect.call

    expect(base).not_to have_received(:establish_connection)
  end
end
# rubocop:enable RSpec/VerifiedDoubles
