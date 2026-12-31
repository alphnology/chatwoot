require 'rails_helper'

RSpec.describe Calling::WhatsappGraph do
  subject(:graph) { described_class.new(channel) }

  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:base_url) { 'https://graph.facebook.com/v22.0/123456789' }
  let(:request_headers) { { 'Authorization' => 'Bearer test_key', 'Content-Type' => 'application/json' } }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:success_body) { { messaging_product: 'whatsapp', success: true }.to_json }
  let(:sdp) { "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n" }

  describe '#calling_settings' do
    it 'returns the calling object of the phone number settings' do
      body = { calling: { status: 'ENABLED', call_icon_visibility: 'DEFAULT', callback_permission_status: 'ENABLED' } }
      stub_request(:get, "#{base_url}/settings")
        .with(headers: request_headers)
        .to_return(status: 200, body: body.to_json, headers: json_headers)

      expect(graph.calling_settings).to eq(
        'status' => 'ENABLED', 'call_icon_visibility' => 'DEFAULT', 'callback_permission_status' => 'ENABLED'
      )
    end

    it 'uses the emulator host for emulator-flagged inboxes' do
      emulated_channel = create(:channel_whatsapp, provider: 'whatsapp_cloud', provider_config: { 'emulator' => true },
                                                   sync_templates: false, validate_provider_config: false)
      request = stub_request(:get, 'http://palomar.test:4800/v22.0/123456789/settings')
                .to_return(status: 200, body: { calling: {} }.to_json, headers: json_headers)

      with_modified_env WHATSAPP_EMULATOR_BASE_URL: 'http://palomar.test:4800' do
        described_class.new(emulated_channel).calling_settings
      end

      expect(request).to have_been_requested
    end
  end

  describe '#update_calling_settings' do
    it 'posts the calling object' do
      request = stub_request(:post, "#{base_url}/settings")
                .with(headers: request_headers, body: { calling: { status: 'ENABLED' } }.to_json)
                .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      expect(graph.update_calling_settings(status: 'ENABLED')).to eq('success' => true)
      expect(request).to have_been_requested
    end
  end

  describe 'call actions' do
    def stub_call_action(body)
      stub_request(:post, "#{base_url}/calls")
        .with(headers: request_headers, body: body.to_json)
        .to_return(status: 200, body: success_body, headers: json_headers)
    end

    it 'pre-accepts with the SDP answer' do
      request = stub_call_action(messaging_product: 'whatsapp', call_id: 'wacid.1', action: 'pre_accept',
                                 session: { sdp_type: 'answer', sdp: sdp })

      graph.pre_accept('wacid.1', sdp)

      expect(request).to have_been_requested
    end

    it 'accepts with the SDP answer and the opaque callback data' do
      request = stub_call_action(messaging_product: 'whatsapp', call_id: 'wacid.1', action: 'accept',
                                 session: { sdp_type: 'answer', sdp: sdp }, biz_opaque_callback_data: 'call-42')

      graph.accept('wacid.1', sdp, callback_data: 'call-42')

      expect(request).to have_been_requested
    end

    it 'leaves out the callback data when none is given' do
      request = stub_call_action(messaging_product: 'whatsapp', call_id: 'wacid.1', action: 'accept',
                                 session: { sdp_type: 'answer', sdp: sdp })

      graph.accept('wacid.1', sdp)

      expect(request).to have_been_requested
    end

    it 'rejects and terminates by call id' do
      reject_request = stub_call_action(messaging_product: 'whatsapp', call_id: 'wacid.1', action: 'reject')
      terminate_request = stub_call_action(messaging_product: 'whatsapp', call_id: 'wacid.1', action: 'terminate')

      graph.reject('wacid.1')
      graph.terminate('wacid.1')

      expect(reject_request).to have_been_requested
      expect(terminate_request).to have_been_requested
    end
  end

  describe '#connect' do
    it 'starts a business-initiated call with the SDP offer and returns the call id' do
      stub_request(:post, "#{base_url}/calls")
        .with(headers: request_headers,
              body: { messaging_product: 'whatsapp', to: '14085551234', action: 'connect',
                      session: { sdp_type: 'offer', sdp: sdp }, biz_opaque_callback_data: '0fS5cePMok' }.to_json)
        .to_return(status: 200, body: { messaging_product: 'whatsapp', calls: [{ id: 'wacid.ABGGFjFVU2AfAgo6V' }] }.to_json,
                   headers: json_headers)

      expect(graph.connect(to: '14085551234', sdp: sdp, callback_data: '0fS5cePMok')).to eq('wacid.ABGGFjFVU2AfAgo6V')
    end

    it 'addresses a business-scoped user id through recipient' do
      request = stub_request(:post, "#{base_url}/calls")
                .with(body: hash_including('recipient' => 'US.13491208655302741918'))
                .to_return(status: 200, body: { calls: [{ id: 'wacid.2' }] }.to_json, headers: json_headers)

      graph.connect(to: 'US.13491208655302741918', sdp: sdp)

      expect(request).to have_been_requested
    end
  end

  describe '#call_permissions' do
    it 'fetches the permission state for a WhatsApp user' do
      body = { messaging_product: 'whatsapp', permission: { status: 'temporary', expiration_time: 1_745_343_479 },
               actions: [{ action_name: 'start_call', can_perform_action: true }] }
      stub_request(:get, "#{base_url}/call_permissions?user_wa_id=15550100456")
        .with(headers: request_headers)
        .to_return(status: 200, body: body.to_json, headers: json_headers)

      result = graph.call_permissions('15550100456')

      expect(result.dig('permission', 'status')).to eq('temporary')
      expect(result['actions'].first['can_perform_action']).to be(true)
    end
  end

  describe '#send_call_permission_request' do
    it 'sends the interactive permission request and returns the message id' do
      body = {
        messaging_product: 'whatsapp', recipient_type: 'individual', to: '15550100655', type: 'interactive',
        interactive: { type: 'call_permission_request', action: { name: 'call_permission_request' },
                       body: { text: 'Allow us to call you about your order.' } }
      }
      stub_request(:post, "#{base_url}/messages")
        .with(headers: request_headers, body: body.to_json)
        .to_return(status: 200, body: { messaging_product: 'whatsapp', messages: [{ id: 'wamid.gBGGFlaCmZ9plHrf2Mh-o' }] }.to_json,
                   headers: json_headers)

      message_id = graph.send_call_permission_request(to: '15550100655', body_text: 'Allow us to call you about your order.')

      expect(message_id).to eq('wamid.gBGGFlaCmZ9plHrf2Mh-o')
    end
  end

  describe 'errors' do
    it 'raises a typed error carrying the Meta code, status and details' do
      error_body = { error: { message: 'No approved call permission found', type: 'OAuthException', code: 138_006,
                              error_data: { details: 'Ensure a call permission has been accepted' }, fbtrace_id: 'A1' } }
      stub_request(:post, "#{base_url}/calls").to_return(status: 401, body: error_body.to_json, headers: json_headers)

      expect { graph.connect(to: '14085551234', sdp: sdp) }.to raise_error(described_class::Error) { |error|
        expect(error.message).to eq('No approved call permission found')
        expect(error.code).to eq(138_006)
        expect(error.http_status).to eq(401)
        expect(error.details).to eq('Ensure a call permission has been accepted')
        expect(error.reason).to eq(:no_call_permission)
      }
    end

    it 'falls back to the HTTP status when the body is not a Graph error' do
      stub_request(:get, "#{base_url}/settings").to_return(status: 502, body: 'Bad gateway')

      expect { graph.calling_settings }.to raise_error(described_class::Error) { |error|
        expect(error.message).to eq('WhatsApp Graph API request failed with HTTP 502')
        expect(error.code).to be_nil
        expect(error.reason).to be_nil
      }
    end
  end
end
