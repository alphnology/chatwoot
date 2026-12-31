require 'rails_helper'

RSpec.describe 'Calling WhatsApp calls API: business-initiated calls', type: :request do
  let(:account) { create(:account) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:contact) { create(:contact, account: account, name: 'Pablo Morales', phone_number: '+16315553602') }
  let(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: inbox, source_id: '16315553602') }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:meta_call_id) { 'wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh' }
  let(:calls_url) { 'https://graph.facebook.com/v22.0/123456789/calls' }
  let(:messages_url) { 'https://graph.facebook.com/v22.0/123456789/messages' }
  let(:connect_success) { graph_response(200, messaging_product: 'whatsapp', calls: [{ id: meta_call_id }]) }

  def graph_response(http_status, body)
    { status: http_status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def graph_error(code, message, http_status = 400)
    graph_response(http_status, error: { message: message, type: 'OAuthException', code: code })
  end

  def stub_connect(response)
    stub_request(:post, calls_url).with(body: hash_including('action' => 'connect')).to_return(response)
  end

  def initiate(params, user = agent)
    post "/api/v1/accounts/#{account.id}/whatsapp_calls/initiate", params: { sdp_offer: 'v=0 offer' }.merge(params),
                                                                   headers: user.create_new_auth_token, as: :json
  end

  before do
    account.enable_features!('channel_voice')
    create(:inbox_member, inbox: inbox, user: agent)
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/initiate' do
    it 'connects the call at Meta with the SDP offer and the call id as callback data' do
      stub_connect(connect_success)

      initiate(conversation_id: conversation.display_id)

      call = Calling::Call.last
      expect(a_request(:post, calls_url).with(body: {
        messaging_product: 'whatsapp', to: '16315553602', action: 'connect',
        session: { sdp_type: 'offer', sdp: 'v=0 offer' }, biz_opaque_callback_data: call.id.to_s
      }.to_json)).to have_been_made
      expect(call).to have_attributes(provider: 'whatsapp', direction: 'outgoing', status: 'ringing', provider_call_id: meta_call_id,
                                      conversation: conversation, contact: contact, accepted_by_agent: agent)
    end

    it 'answers with the call the dashboard tracks' do
      stub_connect(connect_success)

      initiate(conversation_id: conversation.display_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        'id' => Calling::Call.last.id, 'call_id' => meta_call_id, 'provider' => 'whatsapp', 'direction' => 'outgoing',
        'status' => 'ringing', 'conversation_id' => conversation.display_id, 'inbox_id' => inbox.id, 'recording_enabled' => false
      )
      expect(response.parsed_body).not_to have_key('sdp_offer')
    end

    it 'answers with recording on when the inbox records calls' do
      channel.update!(provider_config: channel.provider_config.merge('recording_enabled' => true))
      stub_connect(connect_success)

      initiate(conversation_id: conversation.display_id)

      expect(response.parsed_body['recording_enabled']).to be(true)
    end

    it 'records an outgoing voice_call message from the agent' do
      stub_connect(connect_success)

      initiate(conversation_id: conversation.display_id)

      message = Calling::Call.last.message
      expect(message).to have_attributes(message_type: 'outgoing', content_type: 'voice_call', sender: agent, conversation: conversation)
      expect(message.content_attributes['data']).to include('call_id' => meta_call_id, 'provider' => 'whatsapp', 'direction' => 'outbound',
                                                            'status' => 'ringing')
    end

    it 'calls a contact from the contact panel in their open conversation' do
      stub_connect(connect_success)
      conversation

      expect { initiate(contact_id: contact.id, inbox_id: inbox.id) }.not_to change(Conversation, :count)

      expect(response.parsed_body['conversation_id']).to eq(conversation.display_id)
    end

    it 'starts a conversation for a contact who has none in the inbox' do
      stub_connect(connect_success)

      expect { initiate(contact_id: contact.id, inbox_id: inbox.id) }.to change(Conversation, :count).by(1)

      new_conversation = Conversation.last
      expect(new_conversation.contact_inbox).to have_attributes(source_id: '16315553602', inbox_id: inbox.id)
      expect(response.parsed_body['conversation_id']).to eq(new_conversation.display_id)
    end

    it 'refuses a contact without a WhatsApp identity or phone number' do
      contact.update!(phone_number: nil)

      initiate(contact_id: contact.id, inbox_id: inbox.id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('Contact phone number is required')
    end

    it 'refuses an inbox without voice calling' do
      channel.update!(provider_config: channel.provider_config.merge('calling_enabled' => false))

      initiate(conversation_id: conversation.display_id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('Calling is not enabled for this inbox')
    end

    it 'requires the SDP offer' do
      initiate(conversation_id: conversation.display_id, sdp_offer: '')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('sdp_offer is required')
    end

    it 'rejects an agent without access to the inbox' do
      initiate({ conversation_id: conversation.display_id }, create(:user, account: account, role: :agent))

      expect(response).to have_http_status(:unauthorized)
      expect(Calling::Call.count).to eq(0)
    end

    {
      138_001 => "This contact can't receive WhatsApp calls. They may need to update WhatsApp or accept its latest terms.",
      138_003 => 'This contact is already on a call. Try again when it ends.',
      138_012 => 'The daily limit of WhatsApp calls for this number has been reached. Try again later.'
    }.each do |code, message|
      it "explains Meta's #{code} error and keeps no call" do
        stub_connect(graph_error(code, 'Meta message'))

        initiate(conversation_id: conversation.display_id)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq('error' => message, 'code' => code)
        expect(Calling::Call.count).to eq(0)
        expect(conversation.messages.count).to eq(0)
      end
    end

    it "passes on Meta's message for other Graph errors" do
      stub_connect(graph_error(1, 'An unknown error occurred', 500))

      initiate(conversation_id: conversation.display_id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('An unknown error occurred')
      expect(Calling::Call.count).to eq(0)
    end

    context 'when the contact has not allowed calls (138006)' do
      let(:permission_request_success) { graph_response(200, messaging_product: 'whatsapp', messages: [{ id: 'wamid.gBGGFlaCmZ9plHrf2Mh-o' }]) }

      before do
        stub_connect(graph_error(138_006, 'No approved call permission from the recipient', 401))
        create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, created_at: 1.hour.ago)
        contact.update!(additional_attributes: { 'whatsapp_call_permissions' => { inbox.id.to_s => { 'permanent' => true } } })
      end

      it 'sends a call permission request and tells the dashboard it was requested' do
        request = stub_request(:post, messages_url).with(body: {
          messaging_product: 'whatsapp', recipient_type: 'individual', to: '16315553602', type: 'interactive',
          interactive: { type: 'call_permission_request', action: { name: 'call_permission_request' },
                         body: { text: 'We would like to call you regarding your conversation.' } }
        }.to_json).to_return(permission_request_success)

        initiate(conversation_id: conversation.display_id)

        expect(request).to have_been_requested
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include('status' => 'permission_requested', 'conversation_id' => conversation.display_id)
        expect(Calling::Call.count).to eq(0)
      end

      it 'records the request as an outgoing message of the agent with the inbox body' do
        channel.update!(provider_config: channel.provider_config.merge('call_permission_request_body' => 'Can we call about your order?'))
        stub_request(:post, messages_url).with(body: hash_including('type' => 'interactive')).to_return(permission_request_success)

        initiate(conversation_id: conversation.display_id)

        request_message = conversation.messages.outgoing.last
        expect(request_message).to have_attributes(content: 'Can we call about your order?', sender: agent, source_id: 'wamid.gBGGFlaCmZ9plHrf2Mh-o',
                                                   content_type: 'text')
        expect(request_message.content_attributes['whatsapp_call_permission_request']).to be(true)
      end

      it 'forgets the permission Meta no longer has' do
        stub_request(:post, messages_url).to_return(permission_request_success)

        initiate(conversation_id: conversation.display_id)

        expect(contact.reload.additional_attributes['whatsapp_call_permissions']).to eq({})
      end

      it 'reports a request already pending when Meta limits requests (138009)' do
        stub_request(:post, messages_url).to_return(graph_error(138_009, 'Call Permission Request Limit Hit'))

        initiate(conversation_id: conversation.display_id)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include('status' => 'permission_pending', 'conversation_id' => conversation.display_id)
        expect(conversation.messages.outgoing.count).to eq(0)
      end

      it 'explains a permanent permission Meta already has (138017)' do
        stub_request(:post, messages_url).to_return(graph_error(138_017, 'Permanent permission exists'))

        initiate(conversation_id: conversation.display_id)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq('error' => 'This contact already allows calls from this number. Try calling again.', 'code' => 138_017)
      end

      it 'does not send the request outside the customer service window' do
        conversation.messages.destroy_all
        request = stub_request(:post, messages_url)

        initiate(conversation_id: conversation.display_id)

        expect(request).not_to have_been_requested
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body['error']).to include("hasn't messaged you in the last 24 hours")
      end
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/terminate for a business-initiated call' do
    let(:message) do
      create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :outgoing, content_type: :voice_call,
                       sender: agent, content_attributes: { data: { status: 'ringing', direction: 'outbound' } })
    end
    let(:call) do
      create(:calling_call, conversation: conversation, message: message, direction: :outgoing, accepted_by_agent: agent,
                            provider_call_id: meta_call_id)
    end

    def terminate(user = agent)
      post "/api/v1/accounts/#{account.id}/whatsapp_calls/#{call.id}/terminate", headers: user.create_new_auth_token, as: :json
    end

    it 'cancels a call still ringing the contact at Meta' do
      terminate_request = stub_request(:post, calls_url)
                          .with(body: { messaging_product: 'whatsapp', call_id: meta_call_id, action: 'terminate' }.to_json)
                          .to_return(graph_response(200, success: true))

      terminate

      expect(response).to have_http_status(:ok)
      expect(terminate_request).to have_been_requested
      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'agent_cancelled')
      expect(message.reload.content_attributes['data']).to include('status' => 'no-answer', 'end_reason' => 'agent_cancelled')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', hash_including(id: call.id, status: 'no-answer'))
    end

    it 'hangs up an answered call' do
      call.update!(status: 'in-progress', started_at: 30.seconds.ago)
      stub_request(:post, calls_url).to_return(graph_response(200, success: true))

      terminate

      expect(call.reload).to have_attributes(status: 'completed', end_reason: 'agent_ended', duration_seconds: 30)
    end

    it 'lets only the agent who placed it cancel it' do
      other_agent = create(:user, account: account, role: :agent)
      create(:inbox_member, inbox: inbox, user: other_agent)
      terminate_request = stub_request(:post, calls_url)

      terminate(other_agent)

      expect(response).to have_http_status(:conflict)
      expect(terminate_request).not_to have_been_requested
      expect(call.reload.status).to eq('ringing')
    end
  end
end
