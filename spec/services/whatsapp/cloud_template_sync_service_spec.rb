require 'rails_helper'

# [ALPHNOLOGY] Upstream covers the sync itself in whatsapp_cloud_service_spec.rb; this covers the per-inbox Graph host.
describe Whatsapp::CloudTemplateSyncService do
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false) }
  let(:json) { { 'Content-Type' => 'application/json' } }
  let(:templates_url) { %r{http://emulator\.test/v14\.0/123456789/message_templates} }

  before do
    allow(channel).to receive(:setup_webhooks)
    channel.provider_config = channel.provider_config.merge(
      'emulator' => true, 'business_account_id' => '123456789', 'webhook_messaging_account_id' => '987654321'
    )
  end

  it 'syncs the templates of an emulator inbox from the emulator' do
    stub_request(:get, templates_url).to_return(status: 200, body: { data: [{ name: 'hello' }] }.to_json, headers: json)

    with_modified_env(WHATSAPP_EMULATOR_BASE_URL: 'http://emulator.test') { described_class.new(channel).perform }

    expect(channel.message_templates).to eq([{ 'name' => 'hello' }])
  end

  it 'checks the phone number on the emulator before switching accounts' do
    stub_request(:get, templates_url).to_return(status: 400, body: { error: { error_subcode: 2_388_339 } }.to_json, headers: json)
    phone_numbers = stub_request(:get, %r{http://emulator\.test/v\d+\.\d+/987654321/phone_numbers})
                    .to_return(status: 200, body: { data: [] }.to_json, headers: json)

    with_modified_env(WHATSAPP_EMULATOR_BASE_URL: 'http://emulator.test') { described_class.new(channel).perform }

    expect(phone_numbers).to have_been_requested.at_least_once
  end
end
