require 'rails_helper'

RSpec.describe Calling::WhatsappCloudSettings do
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:settings_url) { 'https://graph.facebook.com/v22.0/123456789/settings' }

  it 'sets the calling status through the WhatsApp Cloud provider service' do
    request = stub_request(:post, settings_url)
              .with(headers: { 'Authorization' => 'Bearer test_key' }, body: { calling: { status: 'ENABLED' } }.to_json)
              .to_return(status: 200, body: { success: true }.to_json, headers: { 'Content-Type' => 'application/json' })

    channel.provider_service.update_calling_status('ENABLED')

    expect(request).to have_been_requested
  end

  it 'sets the callback permission status through the WhatsApp Cloud provider service' do
    request = stub_request(:post, settings_url)
              .with(body: { calling: { callback_permission_status: 'DISABLED' } }.to_json)
              .to_return(status: 200, body: { success: true }.to_json, headers: { 'Content-Type' => 'application/json' })

    channel.provider_service.update_callback_permission_status('DISABLED')

    expect(request).to have_been_requested
  end
end
