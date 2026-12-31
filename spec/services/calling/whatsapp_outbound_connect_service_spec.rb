require 'rails_helper'

RSpec.describe Calling::WhatsappOutboundConnectService do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:other_agent) { create(:user, account: account, role: :agent) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:meta_call_id) { 'wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh' }
  let(:call) do
    create(:calling_call, conversation: conversation, direction: :outgoing, accepted_by_agent: agent, provider_call_id: meta_call_id)
  end
  # Call connect webhook of a business-initiated call, from Meta's business-initiated calls guide
  let(:call_payload) do
    {
      id: meta_call_id, to: '16315553602', from: '16315553601', event: 'connect', timestamp: '1671644824',
      direction: 'BUSINESS_INITIATED', biz_opaque_callback_data: call.id.to_s, session: { sdp_type: 'answer', sdp: 'v=0 answer' }
    }.with_indifferent_access
  end
  let(:value) do
    { messaging_product: 'whatsapp', metadata: { phone_number_id: '123456789' }, calls: [call_payload] }.with_indifferent_access
  end

  def perform
    described_class.new(inbox: inbox, value: value, call_payload: call_payload).perform
  end

  before do
    create(:inbox_member, inbox: inbox, user: agent)
    create(:inbox_member, inbox: inbox, user: other_agent)
  end

  it 'sends the SDP answer to the agent who placed the call only' do
    perform

    expect(ActionCableBroadcastJob).to have_been_enqueued.with(
      [agent.pubsub_token], 'voice_call.outbound_connected',
      hash_including(id: call.id, call_id: meta_call_id, provider: 'whatsapp', status: 'ringing', sdp_answer: 'v=0 answer',
                     conversation_id: conversation.display_id, inbox_id: inbox.id, account_id: account.id)
    )
    expect(call.reload.meta).to include('sdp_answer' => 'v=0 answer')
  end

  it 'finds a call still waiting for its Meta id by the callback data and records the id' do
    call.update!(provider_call_id: Calling::Call.pending_provider_call_id)

    perform

    expect(call.reload.provider_call_id).to eq(meta_call_id)
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.outbound_connected', hash_including(id: call.id))
  end

  it 'sends the answer once when Meta repeats the webhook' do
    perform
    perform

    expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.outbound_connected', anything).once
  end

  it 'keeps the answer of a call that already ended without sending it' do
    call.update!(status: 'no-answer', end_reason: 'not_answered')

    perform

    expect(call.reload.meta).to include('sdp_answer' => 'v=0 answer')
    expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.outbound_connected', anything)
  end

  it 'ignores a call it does not know' do
    call_payload.merge!(id: 'wacid.unknown', biz_opaque_callback_data: 'something else')

    expect { perform }.not_to raise_error
    expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.outbound_connected', anything)
  end
end
