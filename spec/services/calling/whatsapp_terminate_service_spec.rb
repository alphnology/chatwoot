require 'rails_helper'

RSpec.describe Calling::WhatsappTerminateService do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call,
                     content_attributes: { data: { status: 'ringing', ring_user_ids: [agent.id] } })
  end
  let(:call) { create(:calling_call, conversation: conversation, message: message) }
  # Call Terminate webhook values from Meta's user-initiated calls guide
  let(:value) { { messaging_product: 'whatsapp', metadata: { phone_number_id: '123456789' } }.with_indifferent_access }
  let(:missed_payload) do
    { id: call.provider_call_id, from: '16315553602', event: 'terminate', direction: 'USER_INITIATED', timestamp: '1671644824',
      status: 'COMPLETED' }.with_indifferent_access
  end
  let(:answered_payload) do
    missed_payload.merge(start_time: '1671644824', end_time: '1671644944', duration: 120)
  end

  def perform(payload, webhook_value = value)
    described_class.new(inbox: inbox, value: webhook_value, call_payload: payload).perform
  end

  before { create(:inbox_member, inbox: inbox, user: agent) }

  it 'records an answered call as completed with the timing Meta reports' do
    call.update!(status: 'in-progress', accepted_by_agent: agent, started_at: 2.minutes.ago)

    perform(answered_payload)

    expect(call.reload).to have_attributes(status: 'completed', end_reason: 'contact_ended', duration_seconds: 120,
                                           started_at: Time.zone.at(1_671_644_824))
    expect(message.reload.content_attributes['data']).to include('status' => 'completed', 'duration_seconds' => 120)
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(
      [agent.pubsub_token], 'voice_call.ended',
      hash_including(id: call.id, call_id: call.provider_call_id, provider: 'whatsapp', status: 'completed', end_reason: 'contact_ended')
    )
  end

  it 'records a call nobody answered as no-answer' do
    perform(missed_payload)

    expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'not_answered', started_at: nil, duration_seconds: nil)
    expect(message.reload.content_attributes['data']).to include('status' => 'no-answer', 'ring_user_ids' => [agent.id])
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', hash_including(status: 'no-answer'))
  end

  it 'follows a call nobody answered with the missed-call message once, even when Meta repeats the terminate' do
    channel.update!(provider_config: channel.provider_config.merge('missed_call_message_enabled' => true, 'missed_call_message' => 'Missed you'))

    perform(missed_payload)
    perform(missed_payload)

    expect(conversation.messages.template.pluck(:content)).to eq(['Missed you'])
  end

  it 'does not follow an answered call with the missed-call message' do
    channel.update!(provider_config: channel.provider_config.merge('missed_call_message_enabled' => true))
    call.update!(status: 'in-progress', accepted_by_agent: agent, started_at: 2.minutes.ago)

    perform(answered_payload)

    expect(conversation.messages.template).to be_empty
  end

  it 'records a failed call with its error' do
    webhook_value = value.merge(errors: [{ code: 138_002, message: 'Concurrent call limit', href: 'https://example.com' }])

    perform(missed_payload.merge(status: 'FAILED'), webhook_value)

    expect(call.reload).to have_attributes(status: 'failed', end_reason: 'failed')
    expect(call.meta['error']).to eq('code' => 138_002, 'message' => 'Concurrent call limit')
  end

  it 'keeps the outcome of a call the agent already ended and only adds Meta timing' do
    call.update!(status: 'completed', end_reason: 'agent_ended', accepted_by_agent: agent, started_at: 2.minutes.ago, duration_seconds: 118)

    perform(answered_payload)

    expect(call.reload).to have_attributes(status: 'completed', end_reason: 'agent_ended', duration_seconds: 120)
    expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.ended', anything)
  end

  it 'keeps a call an agent rejected as rejected' do
    call.update!(status: 'rejected', end_reason: 'agent_rejected', accepted_by_agent: agent)

    perform(missed_payload)

    expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'agent_rejected')
  end

  it 'ends a business-initiated call still waiting for its Meta id, found by its callback data' do
    call.update!(direction: :outgoing, accepted_by_agent: agent, provider_call_id: Calling::Call.pending_provider_call_id)

    perform(missed_payload.merge(id: 'wacid.HBgLMTIxODU1NTI4MjgVAgARGCAyODRQIAFRoA', direction: 'BUSINESS_INITIATED',
                                 biz_opaque_callback_data: call.id.to_s))

    expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'not_answered',
                                           provider_call_id: 'wacid.HBgLMTIxODU1NTI4MjgVAgARGCAyODRQIAFRoA')
  end

  it 'remembers a terminate whose call is not recorded yet' do
    perform({ id: 'wacid.unknown', event: 'terminate', status: 'COMPLETED' }.with_indifferent_access)

    expect(described_class.ended_before_connect?(inbox, 'wacid.unknown')).to be(true)
    expect(described_class.ended_before_connect?(inbox, 'wacid.other')).to be(false)
  end
end
