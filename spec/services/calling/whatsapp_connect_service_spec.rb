require 'rails_helper'

RSpec.describe Calling::WhatsappConnectService do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:call_id) { 'wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh' }
  let(:calls_url) { 'https://graph.facebook.com/v22.0/123456789/calls' }
  # Call Connect webhook value from Meta's user-initiated calls guide
  let(:value) do
    {
      messaging_product: 'whatsapp',
      metadata: { phone_number_id: '123456789', display_phone_number: '16315553601' },
      contacts: [{ profile: { name: 'Pablo Morales' }, wa_id: '16315553602' }],
      calls: [call_payload]
    }.with_indifferent_access
  end
  let(:call_payload) do
    {
      id: call_id, to: '16315553601', from: '16315553602', event: 'connect', timestamp: '1671644824',
      direction: 'USER_INITIATED', session: { sdp_type: 'offer', sdp: 'v=0 offer' }
    }.with_indifferent_access
  end

  def perform
    described_class.new(inbox: inbox, value: value, call_payload: call_payload).perform
  end

  def bring_online(user)
    OnlineStatusTracker.update_presence(account.id, 'User', user.id)
    OnlineStatusTracker.set_status(account.id, user.id, 'online')
  end

  before do
    account.enable_features!('channel_voice')
    create(:inbox_member, inbox: inbox, user: agent)
  end

  context 'when an agent of the inbox is online and takes calls' do
    before { bring_online(agent) }

    it 'records a ringing call with its voice_call message in a new conversation' do
      expect { perform }.to change(Conversation, :count).by(1).and change(Calling::Call, :count).by(1)

      call = Calling::Call.last
      expect(call).to have_attributes(provider: 'whatsapp', direction: 'incoming', status: 'ringing', provider_call_id: call_id,
                                      inbox_id: inbox.id, sdp_offer: 'v=0 offer')
      expect(call.contact).to have_attributes(name: 'Pablo Morales', phone_number: '+16315553602')
      expect(call.message).to have_attributes(content_type: 'voice_call', message_type: 'incoming', sender: call.contact,
                                              conversation: call.conversation)
      expect(call.message.content_attributes['data']).to include(
        'call_id' => call_id, 'provider' => 'whatsapp', 'status' => 'ringing', 'ring_user_ids' => [agent.id], 'dismissed_user_ids' => []
      )
    end

    it 'rings the agent with the SDP offer, ICE servers and caller' do
      perform
      call = Calling::Call.last

      expect(ActionCableBroadcastJob).to have_been_enqueued.with(
        [agent.pubsub_token], 'voice_call.incoming',
        hash_including(
          id: call.id, call_id: call_id, provider: 'whatsapp', conversation_id: call.conversation.display_id, inbox_id: inbox.id,
          account_id: account.id, sdp_offer: 'v=0 offer', ice_servers: [{ 'urls' => 'stun:stun.l.google.com:19302' }],
          recording_enabled: false, caller: hash_including(name: 'Pablo Morales', phone: '+16315553602')
        )
      )
    end

    it 'rings with recording on when the inbox records calls, and keeps that for the call' do
      channel.update!(provider_config: channel.provider_config.merge('recording_enabled' => true))

      perform

      expect(Calling::Call.last.recording_enabled?).to be(true)
      expect(ActionCableBroadcastJob).to have_been_enqueued.with([agent.pubsub_token], 'voice_call.incoming', hash_including(recording_enabled: true))
    end

    it 'uses the ICE servers configured in WHATSAPP_CALLING_ICE_SERVERS' do
      servers = [{ 'urls' => 'turn:turn.example.com:3478', 'username' => 'octopus', 'credential' => 'secret' }]

      with_modified_env WHATSAPP_CALLING_ICE_SERVERS: servers.to_json do
        perform
      end

      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.incoming', hash_including(ice_servers: servers))
    end

    it 'carries the call on the message.created payload' do
      perform

      expect(ActionCableBroadcastJob).to have_been_enqueued.with(
        include(agent.pubsub_token), 'message.created',
        hash_including(content_type: 'voice_call', call: hash_including(provider_call_id: call_id, status: 'ringing', direction: 'incoming'))
      )
    end

    it 'reuses the open conversation of the contact' do
      perform
      conversation = Calling::Call.last.conversation

      expect do
        described_class.new(inbox: inbox, value: value, call_payload: call_payload.merge(id: 'wacid.second')).perform
      end.not_to change(Conversation, :count)
      expect(Calling::Call.find_by(provider_call_id: 'wacid.second').conversation).to eq(conversation)
    end

    it 'ignores a duplicate connect for the same call' do
      perform

      expect { perform }.not_to change(Calling::Call, :count)
      expect(Message.where(content_type: :voice_call).count).to eq(1)
    end

    it 'does not ring agents who turned calls off or are offline' do
      other_agent = create(:user, account: account, role: :agent)
      create(:inbox_member, inbox: inbox, user: other_agent)
      bring_online(other_agent)
      other_agent.account_users.first.update!(accepts_calls: false)

      perform

      expect(Calling::Call.last.message.content_attributes['data']['ring_user_ids']).to eq([agent.id])
    end

    it 'records a missed call without ringing when Meta ended it before the connect was processed' do
      Calling::WhatsappTerminateService.new(inbox: inbox, value: {}, call_payload: { id: call_id, event: 'terminate' }).perform

      perform

      expect(Calling::Call.last).to have_attributes(status: 'no-answer', end_reason: 'not_answered')
      expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.incoming', anything)
    end
  end

  context 'when the inbox has inbound calls turned off' do
    before do
      bring_online(agent)
      channel.provider_config = channel.provider_config.merge('inbound_calls_enabled' => false)
      channel.save!(validate: false)
    end

    it 'rejects the call at Meta and records it as rejected without ringing' do
      reject_request = stub_request(:post, calls_url)
                       .with(body: { messaging_product: 'whatsapp', call_id: call_id, action: 'reject' }.to_json)
                       .to_return(status: 200, body: { success: true }.to_json, headers: { 'Content-Type' => 'application/json' })

      perform

      expect(reject_request).to have_been_requested
      call = Calling::Call.last
      expect(call).to have_attributes(status: 'rejected', end_reason: 'inbound_calls_disabled')
      expect(call.message.content_attributes['data']).to include('status' => 'rejected', 'ring_user_ids' => [])
      expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.incoming', anything)
    end

    it 'still records the call when Meta refuses the reject' do
      stub_request(:post, calls_url).to_return(status: 400, body: { error: { message: 'Invalid call', code: 100 } }.to_json,
                                               headers: { 'Content-Type' => 'application/json' })

      expect { perform }.to change(Calling::Call, :count).by(1)
      expect(Calling::Call.last.status).to eq('rejected')
    end
  end

  context 'when no agent can take the call' do
    it 'rejects the call at Meta and records it as missed with nobody available' do
      reject_request = stub_request(:post, calls_url).with(body: hash_including(action: 'reject'))
                                                     .to_return(status: 200, body: { success: true }.to_json,
                                                                headers: { 'Content-Type' => 'application/json' })

      perform

      expect(reject_request).to have_been_requested
      expect(Calling::Call.last).to have_attributes(status: 'no-answer', end_reason: 'no_agents_available')
    end
  end
end
