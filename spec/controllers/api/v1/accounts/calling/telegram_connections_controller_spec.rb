require 'rails_helper'

RSpec.describe 'Calling Telegram connection API', type: :request do
  include VoiceGatewayHelpers

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:inbox) { create(:channel_telegram_account, account: account).inbox }
  let(:gateway_account_id) { SecureRandom.uuid }
  let(:setup) { stub_setup(gateway_account_id) }
  let(:connection) { Calling::TelegramConnection.find_by(inbox_id: inbox.id) }
  let(:inbox_url) { "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}" }

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    configure_gateway
    account.enable_features!('telegram_calls')
    setup
  end

  def connect(user: admin, phone_number: '+1 (555) 010-0123')
    post "#{inbox_url}/telegram_calling", params: { phone_number: phone_number }, headers: user.create_new_auth_token, as: :json
  end

  it 'sets the account up at the gateway, subscribes to its events and asks for a code' do
    connect

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('voice_enabled' => true, 'telegram_calling_account' => '+15550100123', 'reauthorization_required' => true,
                                            'recording_enabled' => false, 'inbound_calls_enabled' => true, 'ring_strategy' => 'simultaneous')
    expect(response.body).not_to include('gateway-token', connection.webhook_secret)
    expect(setup[:account].with(body: { name: inbox.name, phone_number: '+15550100123', enabled: true },
                                headers: { 'Authorization' => 'Bearer gateway-token' })).to have_been_requested
    expect(setup[:webhook].with(body: hash_including(
      id: connection.webhook_id, secret: connection.webhook_secret, accounts: [gateway_account_id],
      url: "http://chat.test/webhooks/telegram_calls/#{connection.webhook_id}"
    ))).to have_been_requested
    expect(setup[:login]).to have_been_requested
  end

  it 'leaves nothing behind when the gateway refuses the login' do
    stub_gateway(:post, "accounts/#{gateway_account_id}/auth/start", { error: { message: 'the gateway is at its account limit' } }, status: 409)
    stub_request(:get, /\A#{Regexp.escape(gateway_api('webhooks/'))}/).to_return(status: 404)
    removal = stub_gateway(:delete, "accounts/#{gateway_account_id}")
    connect

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['message']).to eq('the gateway is at its account limit')
    expect(removal.with(headers: { 'If-Match' => '"1"' })).to have_been_requested
    expect(connection).to be_nil
  end

  it 'refuses a number without country code and one another inbox has, before the gateway is asked' do
    connect(phone_number: '555 0100')
    expect(response).to have_http_status(:unprocessable_entity)

    create(:calling_telegram_connection, phone_number: '+15550100123')
    connect
    expect(response).to have_http_status(:unprocessable_entity)
    expect(setup[:account]).not_to have_been_requested
  end

  describe 'with another number' do
    let(:old_id) { SecureRandom.uuid }
    let(:old) do
      create(:calling_telegram_connection, inbox: inbox, account: account, phone_number: '+15550100999', gateway_account_id: old_id,
                                           logged_in: logged_in, provider_config: { 'recording_enabled' => true })
    end
    let(:logged_in) { true }

    before { stub_gateway(:get, "webhooks/#{old.webhook_id}", {}, status: 404) }

    it 'replaces the account, logs the old one out and keeps the settings' do
      connect

      expect(connection).to have_attributes(gateway_account_id: gateway_account_id, logged_in?: false, recording_enabled?: true)
      expect(Calling::Telegram::AccountRemovalJob).to have_been_enqueued.with(old_id)
    end

    it 'keeps a working account when the new one is refused' do
      stub_gateway(:post, 'accounts', { error: { message: 'no' } }, status: 409)
      connect

      expect(connection).to have_attributes(id: old.id, logged_in?: true)
      expect(Calling::Telegram::AccountRemovalJob).not_to have_been_enqueued
    end

    it 'does nothing for the number it has' do
      connect(phone_number: '+15550100999')

      expect(connection).to eq(old)
      expect(setup[:account]).not_to have_been_requested
    end

    context 'when the old one never logged in' do
      let(:logged_in) { false }

      it 'removes it first, as the gateway may have no room for both' do
        stub_gateway(:get, "accounts/#{old_id}", { state: 'AWAITING_CODE', revision: 1 })
        removal = stub_gateway(:delete, "accounts/#{old_id}")
        connect

        expect(removal).to have_been_requested
        expect(connection.phone_number).to eq('+15550100123')
      end
    end
  end

  it 'disconnects even when the gateway is gone' do
    create(:calling_telegram_connection, inbox: inbox, account: account)
    stub_request(:get, /\A#{Regexp.escape(gateway_api('webhooks/'))}/).to_timeout
    delete "#{inbox_url}/telegram_calling", headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('telegram_calling_available' => true, 'voice_enabled' => false)
    expect(connection).to be_nil
  end

  it 'does not remove an account that was set up at the gateway itself' do
    old = create(:calling_telegram_connection, inbox: inbox, account: account, phone_number: nil)
    stub_gateway(:get, "webhooks/#{old.webhook_id}", {}, status: 404)
    delete "#{inbox_url}/telegram_calling", headers: admin.create_new_auth_token, as: :json

    expect(connection).to be_nil
    expect(Calling::Telegram::AccountRemovalJob).not_to have_been_enqueued
  end

  it 'ends the calls in progress when disconnected, so their agents are free again' do
    connection = create(:calling_telegram_connection, inbox: inbox, account: account)
    call = create(:calling_call, conversation: create(:conversation, account: account, inbox: inbox), provider: :telegram,
                                 provider_call_id: SecureRandom.uuid, status: 'in-progress', accepted_by_agent: agent)
    stub_gateway(:get, "calls/#{call.provider_call_id}", gateway_call(call.provider_call_id, state: 'ACTIVE'))
    hangup = stub_gateway(:post, "calls/#{call.provider_call_id}/hangup")
    stub_gateway(:get, "webhooks/#{connection.webhook_id}", {}, status: 404)
    delete "#{inbox_url}/telegram_calling", headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(hangup).to have_been_requested
    expect(call.reload.status).to eq('failed')
  end

  it 'saves the call settings the WhatsApp Calls tab uses, but none that only WhatsApp has' do
    create(:calling_telegram_connection, inbox: inbox, account: account)
    headers = admin.create_new_auth_token
    post "#{inbox_url}/set_call_recording", params: { recording_enabled: true }, headers: headers, as: :json
    patch "#{inbox_url}/call_routing", params: { ring_strategy: 'sequential', business_hours_calls_enabled: true }, headers: headers, as: :json
    expect(response.parsed_body).to include('recording_enabled' => true, 'ring_strategy' => 'sequential', 'business_hours_calls_enabled' => true)

    post "#{inbox_url}/enable_whatsapp_calling", headers: headers, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'is only for administrators and for Telegram Calls inboxes' do
    create(:inbox_member, inbox: inbox, user: agent)
    connect(user: agent)
    expect(response).to have_http_status(:unauthorized)

    [create(:inbox, account: account), *%i[channel_api channel_telegram].map { |channel| create(channel, account: account).inbox }].each do |other|
      url = "/api/v1/accounts/#{account.id}/inboxes/#{other.id}"
      get url, headers: admin.create_new_auth_token, as: :json
      expect(response.parsed_body).not_to have_key('telegram_calling_available')

      post "#{url}/telegram_calling", params: { phone_number: '+15550100123' }, headers: admin.create_new_auth_token, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  it 'is not offered while the account or the installation has it off' do
    account.disable_features!('telegram_calls')
    get inbox_url, headers: admin.create_new_auth_token, as: :json
    expect(response.parsed_body).not_to have_key('telegram_calling_available')

    account.enable_features!('telegram_calls')
    InstallationConfig.find_by(name: 'TELEGRAM_CALLING_GATEWAY_TOKEN').update!(value: nil)
    connect
    expect(response).to have_http_status(:unprocessable_entity)
  end
end
