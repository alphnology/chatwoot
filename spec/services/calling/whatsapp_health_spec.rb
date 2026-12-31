require 'rails_helper'

RSpec.describe Calling::WhatsappHealth do
  let(:provider_config) { { 'calling_enabled' => true, 'source' => 'embedded_signup' } }
  let(:channel) do
    create(:channel_whatsapp, provider: 'whatsapp_cloud', provider_config: provider_config, sync_templates: false, validate_provider_config: false)
  end
  let(:graph_url) { 'https://graph.facebook.com/v22.0' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:subscribed_apps) { [{ 'whatsapp_business_api_data' => { 'id' => 'app1', 'name' => 'Octopus' } }] }
  let(:app_subscriptions) do
    [{ 'object' => 'whatsapp_business_account', 'active' => true, 'fields' => [{ 'name' => 'messages' }, { 'name' => 'calls' }] }]
  end

  before do
    allow(GlobalConfigService).to receive(:load).and_call_original
    allow(GlobalConfigService).to receive(:load).with('WHATSAPP_APP_ID', '').and_return('app1')
    allow(GlobalConfigService).to receive(:load).with('WHATSAPP_APP_SECRET', '').and_return('secret1')
  end

  def stub_graph(path, body, status: 200, query: nil)
    request = stub_request(:get, "#{graph_url}/#{path}")
    request = request.with(query: query) if query
    request.to_return(status: status, body: body.to_json, headers: json_headers)
  end

  def stub_all(calling:)
    stub_graph('123456789/settings', { calling: calling })
    stub_graph('123456789/subscribed_apps', { data: subscribed_apps })
    stub_graph('app1/subscriptions', { data: app_subscriptions }, query: { access_token: 'app1|secret1' })
  end

  it 'reports a healthy number' do
    stub_all(calling: { status: 'ENABLED' })

    expect(described_class.new(channel).perform).to eq(
      meta_status: { status: 'enabled' },
      webhook_subscription: { status: 'configured' },
      eligibility: { status: 'eligible', restrictions: [] }
    )
  end

  it "reports calling off at Meta and Meta's active restrictions" do
    travel_to Time.zone.parse('2026-12-11 12:00:00') do
      stub_all(calling: { status: 'DISABLED', restrictions: { restrictions_list: [
                 { type: 'RESTRICTED_USER_INITIATED_CALLING_CALL_BUTTON_HIDDEN', reason: 'Low pickup',
                   expiration: Time.zone.parse('2027-01-15 10:00').to_i },
                 { type: 'RESTRICTED_BUSINESS_INITIATED_CALLING', reason: 'Expired', expiration: Time.zone.parse('2026-12-01').to_i }
               ] } })

      health = described_class.new(channel).perform

      expect(health[:meta_status]).to eq(status: 'disabled')
      expect(health[:eligibility]).to eq(status: 'restricted',
                                         restrictions: [{ type: 'RESTRICTED_USER_INITIATED_CALLING', expires_at: '2027-01-15T10:00:00Z' }])
    end
  end

  it 'reports the app missing from the WABA' do
    stub_all(calling: { status: 'ENABLED' })
    stub_graph('123456789/subscribed_apps', { data: [{ 'whatsapp_business_api_data' => { 'id' => 'another-app' } }] })

    expect(described_class.new(channel).perform[:webhook_subscription]).to eq(status: 'missing', reason: 'app_not_subscribed')
  end

  it 'reports the calls field missing from the app subscription' do
    app_subscriptions.first['fields'] = [{ 'name' => 'messages' }]
    stub_all(calling: { status: 'ENABLED' })

    expect(described_class.new(channel).perform[:webhook_subscription]).to eq(status: 'missing', reason: 'calls_field_missing')
  end

  it 'checks a manual setup with its own app secret and its subscribed app' do
    channel.provider_config = channel.provider_config.merge('source' => 'manual', 'app_secret' => 'own-secret')
    stub_graph('123456789/settings', { calling: { status: 'ENABLED' } })
    stub_graph('123456789/subscribed_apps', { data: [{ 'whatsapp_business_api_data' => { 'id' => 'own-app' } }] })
    stub_graph('own-app/subscriptions', { data: app_subscriptions }, query: { access_token: 'own-app|own-secret' })

    expect(described_class.new(channel).perform[:webhook_subscription]).to eq(status: 'configured')
  end

  it "checks an inbox with no recorded source against the installation's app" do
    channel.provider_config = channel.provider_config.except('source')
    stub_all(calling: { status: 'ENABLED' })

    expect(described_class.new(channel).perform[:webhook_subscription]).to eq(status: 'configured')
  end

  it 'reports the subscription unverified without the app secret' do
    allow(GlobalConfigService).to receive(:load).with('WHATSAPP_APP_SECRET', '').and_return('')
    stub_all(calling: { status: 'ENABLED' })

    expect(described_class.new(channel).perform[:webhook_subscription]).to eq(status: 'unverified')
  end

  it 'reports every check unverified when Meta fails' do
    stub_request(:get, /graph\.facebook\.com/).to_return(status: 500, body: { error: { message: 'Unavailable' } }.to_json, headers: json_headers)

    expect(described_class.new(channel).perform).to eq(
      meta_status: { status: 'unverified' },
      webhook_subscription: { status: 'unverified' },
      eligibility: { status: 'unverified', restrictions: [] }
    )
  end

  it 'reports the checks unverified when Meta is unreachable' do
    stub_request(:get, /graph\.facebook\.com/).to_timeout

    expect(described_class.new(channel).perform[:meta_status]).to eq(status: 'unverified')
  end
end
