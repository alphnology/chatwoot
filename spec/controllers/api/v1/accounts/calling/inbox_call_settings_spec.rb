require 'rails_helper'

RSpec.describe 'Calling inbox call settings API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:settings_url) { 'https://graph.facebook.com/v22.0/123456789/settings' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }

  before { account.enable_features!('channel_voice') }

  def inbox_url(action)
    "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}/#{action}"
  end

  def inbox_json
    get "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}", headers: admin.create_new_auth_token, as: :json
    response.parsed_body
  end

  describe 'the inbox JSON' do
    it 'exposes the default call settings' do
      expect(inbox_json).to include(
        'recording_enabled' => false, 'transcription_enabled' => false, 'ring_strategy' => 'simultaneous', 'ring_step_seconds' => 20,
        'assignee_rings_first' => true, 'call_cooldown_seconds' => 0, 'business_hours_calls_enabled' => false
      )
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{id}/set_call_recording' do
    it 'stores the recording flag and returns it on the inbox' do
      post inbox_url(:set_call_recording), params: { recording_enabled: true, transcription_enabled: false },
                                           headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('recording_enabled' => true, 'transcription_enabled' => false)
      expect(channel.reload.recording_enabled?).to be(true)
    end

    it 'returns 422 when transcription is turned on' do
      post inbox_url(:set_call_recording), params: { recording_enabled: true, transcription_enabled: true },
                                           headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.transcription_not_supported'))
      expect(channel.reload.recording_enabled?).to be(false)
    end

    it 'returns 422 for a value that is not a boolean' do
      post inbox_url(:set_call_recording), params: { recording_enabled: 'yes' }, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'rejects an agent' do
      post inbox_url(:set_call_recording), params: { recording_enabled: true }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'PATCH /api/v1/accounts/{account.id}/inboxes/{id}/call_routing' do
    let(:routing) do
      { ring_strategy: 'sequential', ring_step_seconds: 30, assignee_rings_first: false, call_cooldown_seconds: 120,
        business_hours_calls_enabled: false }
    end

    it 'stores the routing settings and returns them on the inbox' do
      patch inbox_url(:call_routing), params: routing, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expected = { 'ring_strategy' => 'sequential', 'ring_step_seconds' => 30, 'assignee_rings_first' => false,
                   'call_cooldown_seconds' => 120, 'business_hours_calls_enabled' => false }
      expect(response.parsed_body).to include(expected)
      expect(inbox_json).to include(expected)
    end

    it 'applies the inbox business hours at Meta when they are turned on for calls' do
      inbox.update!(working_hours_enabled: true, timezone: 'America/Mexico_City')
      stub_request(:get, settings_url).to_return(status: 200, body: { calling: { status: 'ENABLED' } }.to_json, headers: json_headers)
      push = stub_request(:post, settings_url)
             .with { |request| JSON.parse(request.body).dig('calling', 'call_hours', 'status') == 'ENABLED' }
             .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      patch inbox_url(:call_routing), params: routing.merge(business_hours_calls_enabled: true), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(push).to have_been_requested
      expect(channel.reload.business_hours_calls_enabled?).to be(true)
    end

    it 'keeps the setting off when Meta rejects the hours' do
      inbox.update!(working_hours_enabled: true)
      stub_request(:get, settings_url).to_return(status: 200, body: { calling: {} }.to_json, headers: json_headers)
      stub_request(:post, settings_url).to_return(status: 400, body: { error: { message: 'Invalid schedule', code: 100 } }.to_json,
                                                  headers: json_headers)

      patch inbox_url(:call_routing), params: routing.merge(business_hours_calls_enabled: true), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq('Invalid schedule')
      expect(channel.reload.business_hours_calls_enabled?).to be(false)
      expect(channel.provider_config['ring_strategy']).to be_nil
    end

    it 'returns 422 for an unknown strategy' do
      patch inbox_url(:call_routing), params: routing.merge(ring_strategy: 'round_robin'), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(channel.reload.provider_config['ring_strategy']).to be_nil
    end

    it 'returns 422 for a ring step outside 10 to 60 seconds' do
      patch inbox_url(:call_routing), params: routing.merge(ring_step_seconds: 5), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq(
        I18n.t('errors.whatsapp.calls.seconds_out_of_range', param: 'ring_step_seconds', min: 10, max: 60)
      )
    end

    it 'returns 422 for a wrap-up time that is not a number of seconds' do
      patch inbox_url(:call_routing), params: routing.merge(call_cooldown_seconds: '60'), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'rejects an agent' do
      patch inbox_url(:call_routing), params: routing, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
