require 'rails_helper'

RSpec.describe 'Calling inbox settings API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:graph_url) { 'https://graph.facebook.com/v22.0/123456789' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:meta_error) do
    { error: { message: 'Calling APIs cannot be enabled for this phone number.', type: 'OAuthException', code: 138_015 } }.to_json
  end

  before { account.enable_features!('channel_voice') }

  def inbox_url(action, target = inbox)
    "/api/v1/accounts/#{account.id}/inboxes/#{target.id}/#{action}"
  end

  def unsupported_inbox
    create(:channel_whatsapp, account: account, provider: 'default', sync_templates: false, validate_provider_config: false).inbox
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{id}/enable_whatsapp_calling' do
    it 'enables calling at Meta, subscribes the calls webhook field and returns the inbox' do
      settings_request = stub_request(:post, "#{graph_url}/settings")
                         .with(body: { calling: { status: 'ENABLED' } }.to_json)
                         .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)
      subscription_request = stub_request(:post, "#{graph_url}/subscribed_apps")
                             .with(body: hash_including('subscribed_fields' => %w[messages smb_message_echoes calls]))
                             .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)
      stub_request(:post, graph_url).to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      post inbox_url(:enable_whatsapp_calling), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(settings_request).to have_been_requested
      expect(subscription_request).to have_been_requested
      expect(channel.reload.provider_config['calling_enabled']).to be(true)
      expect(response.parsed_body).to include('id' => inbox.id, 'voice_enabled' => true)
    end

    it 'returns 422 with the Meta message and leaves calling off when Meta rejects it' do
      stub_request(:post, "#{graph_url}/settings").to_return(status: 400, body: meta_error, headers: json_headers)

      post inbox_url(:enable_whatsapp_calling), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq('error' => 'Calling APIs cannot be enabled for this phone number.',
                                         'message' => 'Calling APIs cannot be enabled for this phone number.')
      expect(channel.reload.provider_config['calling_enabled']).to be_nil
    end

    it 'rejects an agent' do
      post inbox_url(:enable_whatsapp_calling), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 422 for an inbox that cannot call' do
      post inbox_url(:enable_whatsapp_calling, unsupported_inbox), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.unsupported_inbox'))
    end

    it 'returns 422 for a non-WhatsApp inbox' do
      api_inbox = create(:channel_api, account: account).inbox

      post inbox_url(:enable_whatsapp_calling, api_inbox), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'returns 422 when the account does not have voice calling' do
      account.disable_features!('channel_voice')

      post inbox_url(:enable_whatsapp_calling), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.feature_disabled'))
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{id}/disable_whatsapp_calling' do
    before do
      channel.update!(provider_config: channel.provider_config.merge('calling_enabled' => true))
    end

    it 'turns calling off and drops the calls webhook field' do
      subscription_request = stub_request(:post, "#{graph_url}/subscribed_apps")
                             .with(body: hash_including('subscribed_fields' => %w[messages smb_message_echoes]))
                             .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)
      stub_request(:post, graph_url).to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      post inbox_url(:disable_whatsapp_calling), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(subscription_request).to have_been_requested
      expect(channel.reload.provider_config['calling_enabled']).to be(false)
      expect(response.parsed_body['voice_enabled']).to be(false)
    end

    it 'still lets admins turn calling off after the account loses voice calling' do
      account.disable_features!('channel_voice')
      stub_request(:post, /graph\.facebook\.com/).to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      post inbox_url(:disable_whatsapp_calling), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(channel.reload.provider_config['calling_enabled']).to be(false)
    end

    it 'rejects an agent' do
      post inbox_url(:disable_whatsapp_calling), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
      expect(channel.reload.provider_config['calling_enabled']).to be(true)
    end

    it 'returns 422 for an inbox that cannot call' do
      post inbox_url(:disable_whatsapp_calling, unsupported_inbox), headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{id}/set_inbound_calls' do
    it 'stores the inbound calls flag and returns it on the inbox' do
      post inbox_url(:set_inbound_calls), params: { inbound_calls_enabled: false }, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(channel.reload.provider_config['inbound_calls_enabled']).to be(false)
      expect(response.parsed_body['inbound_calls_enabled']).to be(false)

      post inbox_url(:set_inbound_calls), params: { inbound_calls_enabled: true }, headers: admin.create_new_auth_token, as: :json

      expect(channel.reload.provider_config['inbound_calls_enabled']).to be(true)
    end

    it 'returns 422 for a value that is not a boolean' do
      post inbox_url(:set_inbound_calls), params: { inbound_calls_enabled: 'no' }, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(channel.reload.provider_config).not_to have_key('inbound_calls_enabled')
    end

    it 'rejects an agent' do
      post inbox_url(:set_inbound_calls), params: { inbound_calls_enabled: false }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 422 for an inbox that cannot call' do
      post inbox_url(:set_inbound_calls, unsupported_inbox), params: { inbound_calls_enabled: false },
                                                             headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{id}/set_whatsapp_callback_permission' do
    it 'turns the callback permission prompt on at Meta and stores it' do
      settings_request = stub_request(:post, "#{graph_url}/settings")
                         .with(body: { calling: { callback_permission_status: 'ENABLED' } }.to_json)
                         .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      post inbox_url(:set_whatsapp_callback_permission), params: { enabled: true }, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(settings_request).to have_been_requested
      expect(channel.reload.provider_config['callback_permission_enabled']).to be(true)
      expect(response.parsed_body.dig('provider_config', 'callback_permission_enabled')).to be(true)
    end

    it 'turns it off at Meta' do
      settings_request = stub_request(:post, "#{graph_url}/settings")
                         .with(body: { calling: { callback_permission_status: 'DISABLED' } }.to_json)
                         .to_return(status: 200, body: { success: true }.to_json, headers: json_headers)

      post inbox_url(:set_whatsapp_callback_permission), params: { enabled: false }, headers: admin.create_new_auth_token, as: :json

      expect(settings_request).to have_been_requested
      expect(channel.reload.provider_config['callback_permission_enabled']).to be(false)
    end

    it 'returns 422 with the Meta message and keeps the stored state when Meta rejects it' do
      stub_request(:post, "#{graph_url}/settings").to_return(status: 400, body: meta_error, headers: json_headers)

      post inbox_url(:set_whatsapp_callback_permission), params: { enabled: true }, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq('Calling APIs cannot be enabled for this phone number.')
      expect(channel.reload.provider_config).not_to have_key('callback_permission_enabled')
    end

    it 'returns 422 for a value that is not a boolean' do
      post inbox_url(:set_whatsapp_callback_permission), params: {}, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'rejects an agent' do
      post inbox_url(:set_whatsapp_callback_permission), params: { enabled: true }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 422 for an inbox that cannot call' do
      post inbox_url(:set_whatsapp_callback_permission, unsupported_inbox), params: { enabled: true },
                                                                            headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
