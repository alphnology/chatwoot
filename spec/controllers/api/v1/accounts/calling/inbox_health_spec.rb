require 'rails_helper'

RSpec.describe 'Inbox health calling checks', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:health_service) { instance_double(Whatsapp::HealthService, sync_health_status!: { status: 'CONNECTED' }) }
  let(:url) { "/api/v1/accounts/#{account.id}/inboxes/#{channel.inbox.id}/health" }

  before do
    account.enable_features!('channel_voice')
    allow(Whatsapp::HealthService).to receive(:new).and_return(health_service)
  end

  it 'adds the calling checks for an inbox with calling on' do
    stub_request(:get, 'https://graph.facebook.com/v22.0/123456789/settings')
      .to_return(status: 200, body: { calling: { status: 'ENABLED' } }.to_json, headers: { 'Content-Type' => 'application/json' })
    stub_request(:get, 'https://graph.facebook.com/v22.0/123456789/subscribed_apps')
      .to_return(status: 200, body: { data: [] }.to_json, headers: { 'Content-Type' => 'application/json' })

    get url, headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(
      'status' => 'CONNECTED',
      'calling' => {
        'meta_status' => { 'status' => 'enabled' },
        'webhook_subscription' => { 'status' => 'missing', 'reason' => 'app_not_subscribed' },
        'eligibility' => { 'status' => 'eligible', 'restrictions' => [] }
      }
    )
  end

  it 'still answers when Meta fails the calling checks' do
    stub_request(:get, /graph\.facebook\.com/).to_return(status: 500, body: '')

    get url, headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig('calling', 'meta_status')).to eq('status' => 'unverified')
  end

  it 'leaves the calling checks out when calling is off' do
    channel.update!(provider_config: channel.provider_config.merge('calling_enabled' => false))

    get url, headers: admin.create_new_auth_token, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).not_to have_key('calling')
  end
end
