require 'rails_helper'

RSpec.describe Calling::Telegram::AccountRemovalJob do
  include VoiceGatewayHelpers

  let(:id) { SecureRandom.uuid }

  before { configure_gateway }

  it 'logs the account out first and removes it once that is done' do
    logout = stub_gateway(:post, "accounts/#{id}/auth/logout", {}, status: 202)
    removal = stub_gateway(:delete, "accounts/#{id}", {}, status: 200)
    stub_gateway(:get, "accounts/#{id}", { state: 'CONNECTED', revision: 3 })
    described_class.perform_now(id)

    expect(logout).to have_been_requested
    expect(removal).not_to have_been_requested
    expect(described_class).to have_been_enqueued.with(id)

    stub_gateway(:get, "accounts/#{id}", { state: 'AWAITING_CODE', revision: 3 })
    described_class.perform_now(id)
    expect(removal.with(headers: { 'If-Match' => '"3"' })).to have_been_requested
  end

  it 'waits while the account reconnects, as it may be logged in' do
    stub_gateway(:get, "accounts/#{id}", { state: 'RECONNECTING', revision: 3 })
    described_class.perform_now(id)

    expect(described_class).to have_been_enqueued.with(id)
  end

  it 'has nothing to do for an account that is gone' do
    stub_gateway(:get, "accounts/#{id}", { error: { message: 'not found' } }, status: 404)

    expect { described_class.perform_now(id) }.not_to have_enqueued_job
  end
end
