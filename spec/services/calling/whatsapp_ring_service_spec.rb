require 'rails_helper'

RSpec.describe Calling::WhatsappRingService do
  let(:account) { create(:account) }
  let(:routing) { {} }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true }.merge(routing),
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:first_agent) { create(:user, account: account, role: :agent) }
  let(:second_agent) { create(:user, account: account, role: :agent) }
  let(:ring_user_ids) { [first_agent.id] }
  let(:message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call,
                     content_attributes: { data: { status: 'ringing', ring_user_ids: ring_user_ids, dismissed_user_ids: [] } })
  end
  let(:call) do
    create(:calling_call, conversation: conversation, message: message, meta: { 'sdp_offer' => 'v=0 offer' },
                          ring_state: { 'phase' => 'strategy', 'step' => 1 })
  end
  let(:calls_url) { 'https://graph.facebook.com/v22.0/123456789/calls' }
  let!(:reject_request) do
    stub_request(:post, calls_url).with(body: hash_including('action' => 'reject'))
                                  .to_return(status: 200, body: { success: true }.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  def bring_online(user)
    OnlineStatusTracker.update_presence(account.id, 'User', user.id)
    OnlineStatusTracker.set_status(account.id, user.id, 'online')
  end

  def advance(step = 1)
    described_class.new(call: call).advance(step)
  end

  def ringing_ids
    message.reload.content_attributes['data']['ring_user_ids']
  end

  before do
    [first_agent, second_agent].each do |agent|
      create(:inbox_member, inbox: inbox, user: agent)
      bring_online(agent)
    end
  end

  context 'when the inbox rings one agent at a time' do
    let(:routing) { { 'ring_strategy' => 'sequential', 'ring_step_seconds' => 15 } }

    it 'adds the next agent, keeps the first ringing and schedules the next step' do
      advance

      expect(ringing_ids).to eq([first_agent.id, second_agent.id])
      expect(ActionCableBroadcastJob).to have_been_enqueued.with([second_agent.pubsub_token], 'voice_call.incoming', hash_including(id: call.id))
      expect(call.reload.ring_state['step']).to eq(2)
      expect(Calling::WhatsappRingStepJob).to have_been_enqueued.with(call.id, 2)
    end

    it 'rings the agents through the step job, each step adding one' do
      third_agent = create(:user, account: account, role: :agent)
      create(:inbox_member, inbox: inbox, user: third_agent)
      bring_online(third_agent)

      Calling::WhatsappRingStepJob.perform_now(call.id, 1)
      expect(ringing_ids).to eq([first_agent.id, second_agent.id])

      Calling::WhatsappRingStepJob.perform_now(call.id, 2)
      expect(ringing_ids).to eq([first_agent.id, second_agent.id, third_agent.id])
    end

    it 'does nothing once the call stopped ringing' do
      call.update!(status: 'no-answer', end_reason: 'not_answered')

      advance

      expect(ringing_ids).to eq([first_agent.id])
      expect(Calling::WhatsappRingStepJob).not_to have_been_enqueued
    end

    it 'does nothing once an agent claimed the call' do
      call.update!(accepted_by_agent: first_agent)

      advance

      expect(ringing_ids).to eq([first_agent.id])
    end

    it 'does nothing for a step a newer one replaced' do
      call.update!(ring_state: call.ring_state.merge('step' => 2))

      advance(1)

      expect(ringing_ids).to eq([first_agent.id])
      expect(Calling::WhatsappRingStepJob).not_to have_been_enqueued
    end

    it 'schedules no step past the time Meta rings a call' do
      call.update!(created_at: 80.seconds.ago)

      advance

      expect(ringing_ids).to eq([first_agent.id, second_agent.id])
      expect(Calling::WhatsappRingStepJob).not_to have_been_enqueued
    end
  end

  context 'when the assignee rang first and the inbox rings everyone' do
    before { call.update!(ring_state: { 'phase' => 'assignee', 'assignee_id' => first_agent.id, 'step' => 1 }) }

    it 'rings every other available agent and stops stepping' do
      advance

      expect(ringing_ids).to eq([first_agent.id, second_agent.id])
      expect(call.reload.ring_state['phase']).to eq('strategy')
      expect(Calling::WhatsappRingStepJob).not_to have_been_enqueued
    end
  end

  context 'when the caller waits because every agent is busy' do
    let(:ring_user_ids) { [] }
    let!(:busy_call) do
      create(:calling_call, conversation: create(:conversation, account: account, inbox: inbox), accepted_by_agent: first_agent,
                            status: 'in-progress', started_at: 1.minute.ago)
    end

    before { second_agent.account_users.first.update!(accepts_calls: false) }

    it 'keeps waiting, then rings the first agent who frees up' do
      advance(1)

      expect(ringing_ids).to eq([])
      expect(Calling::WhatsappRingStepJob).to have_been_enqueued.with(call.id, 2)
      expect(reject_request).not_to have_been_requested

      busy_call.update!(status: 'completed', duration_seconds: 60)
      advance(2)

      expect(ringing_ids).to eq([first_agent.id])
      expect(ActionCableBroadcastJob).to have_been_enqueued.with([first_agent.pubsub_token], 'voice_call.incoming', hash_including(id: call.id))
    end

    it 'ends the call as missed when nobody can take it any more' do
      first_agent.account_users.first.update!(accepts_calls: false)

      advance

      expect(reject_request).to have_been_requested
      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'no_agents_available')
    end
  end

  context 'when every agent the call rang dismissed it' do
    let(:message) do
      create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call,
                       content_attributes: { data: { status: 'ringing', ring_user_ids: [], dismissed_user_ids: [first_agent.id, second_agent.id] } })
    end

    it 'rejects the call at Meta and records it as missed' do
      advance

      expect(reject_request).to have_been_requested
      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'all_agents_dismissed')
      expect(message.reload.content_attributes['data']).to include('status' => 'no-answer', 'end_reason' => 'all_agents_dismissed')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', hash_including(id: call.id))
    end
  end
end
