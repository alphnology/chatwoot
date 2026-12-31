require 'rails_helper'

RSpec.describe 'Calling Telegram connection API', type: :request do
  include VoiceGatewayHelpers

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:inbox) { create(:channel_api, account: account).inbox }
  let(:gateway_account_id) { SecureRandom.uuid }
  let(:accounts) { [{ id: gateway_account_id, name: 'Support line', state: 'CONNECTED' }] }
  let(:connection) { inbox.reload.telegram_calling_connection }
  let(:inbox_url) { "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}" }

  around do |example|
    with_modified_env(TELEGRAM_CALLING_GATEWAY_URL: VoiceGatewayHelpers::GATEWAY_URL, TELEGRAM_CALLING_WEBHOOK_BASE_URL: 'http://chat.test/') do
      example.run
    end
  end

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    account.enable_features!('channel_voice')
    stub_gateway(:get, 'accounts', { items: accounts })
  end

  def connect(user: admin, **params)
    post "#{inbox_url}/telegram_calling", params: { api_token: 'gateway-token', **params }, headers: user.create_new_auth_token, as: :json
  end

  it 'connects the only account of the token and subscribes to its events' do
    webhook = stub_gateway(:post, 'webhooks', {}, status: 201)
    connect

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('voice_enabled' => true, 'telegram_calling_account' => 'Support line', 'recording_enabled' => false,
                                            'inbound_calls_enabled' => true, 'ring_strategy' => 'simultaneous')
    expect(response.body).not_to include('gateway-token', connection.webhook_secret)
    expect(webhook.with(body: hash_including(
      id: connection.webhook_id, secret: connection.webhook_secret, accounts: [gateway_account_id],
      url: "http://chat.test/webhooks/telegram_calls/#{connection.webhook_id}"
    ))).to have_been_requested
  end

  it 'asks which account when the token reaches several' do
    accounts << { id: SecureRandom.uuid, name: 'Sales line' }
    stub_gateway(:get, 'accounts', { items: accounts })
    connect

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['accounts'].pluck('name')).to eq(['Support line', 'Sales line'])

    stub_gateway(:post, 'webhooks', {}, status: 201)
    connect(gateway_account_id: accounts.last[:id])
    expect(connection.gateway_account_name).to eq('Sales line')
  end

  it 'saves nothing when the gateway refuses the token or the subscription' do
    stub_gateway(:post, 'webhooks', { error: { message: 'insufficient permission' } }, status: 403)
    connect

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['message']).to eq('insufficient permission')
    expect(connection).to be_nil
  end

  it 'refuses an account another inbox takes calls for' do
    create(:calling_telegram_connection, gateway_account_id: gateway_account_id)
    connect

    expect(response).to have_http_status(:unprocessable_entity)
    expect(connection).to be_nil
  end

  it 'replaces the subscription when connected again and keeps the settings' do
    old = create(:calling_telegram_connection, inbox: inbox, account: account, provider_config: { 'recording_enabled' => true })
    stub_gateway(:get, "webhooks/#{old.webhook_id}", { revision: 3 })
    removal = stub_gateway(:delete, "webhooks/#{old.webhook_id}")
    stub_gateway(:post, 'webhooks', {}, status: 201)
    connect

    expect(removal.with(headers: { 'If-Match' => '"3"' })).to have_been_requested
    expect(connection).to have_attributes(id: old.id, gateway_account_id: gateway_account_id, recording_enabled?: true)
  end

  it 'disconnects even when the gateway is gone' do
    create(:calling_telegram_connection, inbox: inbox, account: account)
    stub_request(:get, /\A#{Regexp.escape(gateway_api('webhooks/'))}/).to_timeout
    delete "#{inbox_url}/telegram_calling", headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('telegram_calling_available' => true, 'voice_enabled' => false)
    expect(connection).to be_nil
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

  it 'is only for administrators and for inboxes that can have Telegram calls' do
    create(:inbox_member, inbox: inbox, user: agent)
    connect(user: agent)
    expect(response).to have_http_status(:unauthorized)

    web = create(:inbox, account: account)
    post "/api/v1/accounts/#{account.id}/inboxes/#{web.id}/telegram_calling",
         params: { api_token: 'x' }, headers: admin.create_new_auth_token, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'is not offered without a gateway' do
    with_modified_env(TELEGRAM_CALLING_GATEWAY_URL: nil) do
      get inbox_url, headers: admin.create_new_auth_token, as: :json
      expect(response.parsed_body).not_to have_key('telegram_calling_available')
    end
  end
end
