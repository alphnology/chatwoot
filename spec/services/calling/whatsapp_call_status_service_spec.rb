require 'rails_helper'

RSpec.describe Calling::WhatsappCallStatusService do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:meta_call_id) { 'wacid.ABGGFjFVU2AfAgo6V' }
  let(:message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :outgoing, content_type: :voice_call,
                     sender: agent, content_attributes: { data: { status: 'ringing', direction: 'outbound' } })
  end
  let(:call) do
    create(:calling_call, conversation: conversation, message: message, direction: :outgoing, accepted_by_agent: agent,
                          provider_call_id: meta_call_id)
  end

  # Call status webhook entry from Meta's business-initiated calls guide
  def status_payload(status)
    { id: meta_call_id, timestamp: '1671644824', type: 'call', status: status, recipient_id: '16315553602',
      biz_opaque_callback_data: call.id.to_s }.with_indifferent_access
  end

  def perform(status)
    described_class.new(inbox: inbox, status_payload: status_payload(status)).perform
  end

  before { create(:inbox_member, inbox: inbox, user: agent) }

  it 'notes RINGING without changing the call' do
    perform('RINGING')

    expect(call.reload).to have_attributes(status: 'ringing', meta: include('contact_ringing_at' => 1_671_644_824))
    expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, a_string_starting_with('voice_call.'), anything)
  end

  it 'puts an ACCEPTED call in progress and tells the agent who placed it' do
    perform('ACCEPTED')

    expect(call.reload).to have_attributes(status: 'in-progress', started_at: Time.zone.at(1_671_644_824))
    expect(message.reload.content_attributes['data']).to include('status' => 'in-progress')
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(
      [agent.pubsub_token], 'voice_call.outbound_accepted', hash_including(id: call.id, call_id: meta_call_id, provider: 'whatsapp')
    )
  end

  it 'records a REJECTED call as declined by the contact and ends it for the dashboard' do
    perform('REJECTED')

    expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'contact_rejected')
    expect(message.reload.content_attributes['data']).to include('status' => 'rejected', 'end_reason' => 'contact_rejected')
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', hash_including(status: 'rejected'))
  end

  it 'ignores a repeated ACCEPTED' do
    perform('ACCEPTED')
    perform('ACCEPTED')

    expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.outbound_accepted', anything).once
  end

  it 'leaves a call that already ended alone' do
    call.update!(status: 'no-answer', end_reason: 'agent_cancelled')

    perform('ACCEPTED')

    expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'agent_cancelled')
  end

  it 'applies a status that arrives before Meta returned the call id' do
    call.update!(provider_call_id: Calling::Call.pending_provider_call_id)

    perform('ACCEPTED')

    expect(call.reload).to have_attributes(provider_call_id: meta_call_id, status: 'in-progress')
  end

  it 'does not apply statuses to inbound calls' do
    call.update!(direction: :incoming)

    perform('REJECTED')

    expect(call.reload.status).to eq('ringing')
  end
end
