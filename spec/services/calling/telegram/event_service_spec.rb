require 'rails_helper'

RSpec.describe Calling::Telegram::EventService do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection) }
  let(:inbox) { connection.inbox }
  let(:account) { inbox.account }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:call_id) { SecureRandom.uuid }
  let(:call) { Calling::Call.telegram.find_by(provider_call_id: call_id) }

  before do
    configure_gateway
    create(:inbox_member, inbox: inbox, user: agent)
    bring_online(account, agent)
  end

  def handle(type, **data)
    described_class.new(connection: connection.reload, event: { 'type' => type, 'data' => { call_id: call_id, **data }.stringify_keys }).perform
  end

  def ring(**changes)
    stub_gateway(:get, "calls/#{call_id}", gateway_call(call_id, **changes))
    handle('call.incoming')
  end

  describe "the account's Telegram login" do
    def account_state(state)
      stub_gateway(:get, "accounts/#{connection.gateway_account_id}", { state: state })
      handle('account.observed_state')
      connection.reload.logged_in?
    end

    it 'is read from the gateway, and dashboards are told when it ends' do
      expect(account_state('AWAITING_CODE')).to be(false)
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'account.cache_invalidated', anything)
      expect(account_state('CONNECTED')).to be(true)
    end

    it 'is not taken as ended while the gateway reconnects' do
      expect(account_state('RECONNECTING')).to be(true)
    end
  end

  describe 'an incoming call' do
    it 'rings the available agents in a conversation of the caller' do
      ring

      expect(call).to have_attributes(status: 'ringing', direction: 'incoming', ringing_user_ids: [agent.id])
      expect(call.contact).to have_attributes(name: 'Ana Pérez')
      expect(call.contact.additional_attributes).to include('social_telegram_user_id' => 777_001, 'username' => 'anap')
      expect(call.conversation.contact_inbox.source_id).to eq('777001')
      expect(call.message).to have_attributes(content_type: 'voice_call', content: 'Telegram Call', sender: call.contact)
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(
        [agent.pubsub_token], 'voice_call.incoming',
        hash_including(id: call.id, call_id: call_id, provider: 'telegram', recording_enabled: false, caller: hash_including(name: 'Ana Pérez'))
      )
    end

    it 'joins the conversation of the messages the caller sent' do
      contact_inbox = create(:contact_inbox, inbox: inbox, source_id: '777001', contact: create(:contact, account: account, name: 'Known'))
      conversation = create(:conversation, account: account, inbox: inbox, contact: contact_inbox.contact, contact_inbox: contact_inbox)
      ring

      expect(call.conversation).to eq(conversation)
      expect(call.contact.name).to eq('Known')
    end

    it 'lists the caller among the contacts' do
      ring

      expect(account.contacts.resolved_contacts).to contain_exactly(call.contact)
      expect(call.contact.identifier).to eq('telegram:777001')
    end

    it 'keeps one contact for a person who calls two inboxes' do
      known = create(:contact, account: account, identifier: 'telegram:777001')
      ring

      expect(call.contact).to eq(known)
      expect(call.conversation.inbox).to eq(inbox)
    end

    it 'lists a caller the inbox already knew, unless another contact has the identifier' do
      known = create(:contact, account: account)
      create(:contact_inbox, inbox: inbox, source_id: '777001', contact: known)
      other = create(:contact, account: account, identifier: 'telegram:777001')
      ring
      expect(known.reload.identifier).to be_nil

      other.destroy!
      handle('call.caller')
      expect(known.reload.identifier).to eq('telegram:777001')
    end

    it 'records a repeated event once' do
      ring

      expect { handle('call.incoming') }.not_to change(Calling::Call, :count)
    end

    it 'records a call that ended before the event was read as missed, without ringing' do
      ring(state: 'MISSED')

      expect(call).to have_attributes(status: 'no-answer', end_reason: 'not_answered')
      expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.incoming', anything)
    end

    it 'ignores a call answered somewhere else' do
      ring(state: 'ACTIVE')

      expect(call).to be_nil
    end

    context 'when the inbox does not take it' do
      let!(:hangup) { stub_gateway(:post, "calls/#{call_id}/hangup") }

      it 'declines and records it when no agent is available' do
        OnlineStatusTracker.set_status(account.id, agent.id, 'offline')
        ring

        expect(hangup.with(headers: { 'If-Match' => '"2"', 'Authorization' => 'Bearer gateway-token' })).to have_been_requested
        expect(call).to have_attributes(status: 'no-answer', end_reason: 'no_agents_available')
      end

      it 'declines it when incoming calls are off' do
        connection.update!(provider_config: { 'inbound_calls_enabled' => false })
        ring

        expect(hangup).to have_been_requested
        expect(call).to have_attributes(status: 'rejected', end_reason: 'inbound_calls_disabled')
      end

      it 'declines it outside business hours when they apply to calls' do
        connection.update!(provider_config: { 'business_hours_calls_enabled' => true })
        inbox.update!(working_hours_enabled: true)
        inbox.working_hours.find_each { |day| day.update!(closed_all_day: true, open_all_day: false) }
        ring

        expect(hangup).to have_been_requested
        expect(call).to have_attributes(status: 'no-answer', end_reason: 'outside_working_hours')
      end

      it 'declines a blocked contact without a trace' do
        create(:contact_inbox, inbox: inbox, source_id: '777001', contact: create(:contact, account: account, blocked: true))
        expect { ring }.not_to change(Conversation, :count)

        expect(hangup).to have_been_requested
        expect(call).to be_nil
      end
    end
  end

  it 'names the caller, also on the ringing cards, once the gateway knows them' do
    ring(caller: nil)
    expect(call.contact.name).to eq('Telegram 777001')

    stub_gateway(:get, "calls/#{call_id}", gateway_call(call_id))
    handle('call.caller')
    expect(call.contact.reload).to have_attributes(name: 'Ana Pérez', additional_attributes: include('username' => 'anap'))
    expect(ActionCableBroadcastJob).to have_been_enqueued.with(
      [agent.pubsub_token], 'voice_call.incoming', hash_including(id: call.id, caller: hash_including(name: 'Ana Pérez'))
    ).once
  end

  describe 'the end of a call' do
    before { ring }

    it 'is a missed call when nobody answered' do
      handle('call.state', state: 'MISSED')

      expect(call).to have_attributes(status: 'no-answer', end_reason: 'not_answered')
      expect(call.message.content_attributes['data']).to include('status' => 'no-answer')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(include(agent.pubsub_token), 'voice_call.ended', hash_including(id: call.id))
    end

    it 'completes an answered call with its duration' do
      call.update!(status: 'in-progress', started_at: 42.seconds.ago, accepted_by_agent: agent)
      handle('call.state', state: 'ENDED')

      expect(call.reload).to have_attributes(status: 'completed', end_reason: 'contact_ended', duration_seconds: be_within(1).of(42))
    end

    it 'leaves a call the agent already ended' do
      call.update!(status: 'completed', end_reason: 'agent_ended', duration_seconds: 5)
      handle('call.state', state: 'ENDED')

      expect(call.reload).to have_attributes(end_reason: 'agent_ended', duration_seconds: 5)
    end

    it 'keeps ringing while the call is still going' do
      handle('call.state', state: 'ANSWERING')

      expect(call.reload.status).to eq('ringing')
    end
  end

  describe 'a call to a contact' do
    let(:conversation) { create(:conversation, account: account, inbox: inbox) }

    before do
      message = create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :outgoing, content_type: :voice_call,
                                 content_attributes: { data: { status: 'ringing' } })
      create(:calling_call, conversation: conversation, message: message, provider: :telegram, provider_call_id: call_id,
                            direction: :outgoing, status: 'ringing', accepted_by_agent: agent)
    end

    def finish(state, reason)
      stub_gateway(:get, "calls/#{call_id}", gateway_call(call_id, state: state, end_reason: reason))
      handle('call.state', state: state)
      call.reload
    end

    it 'starts when they answer, once' do
      2.times { handle('call.state', state: 'ACTIVE') }

      expect(call).to have_attributes(status: 'in-progress', started_at: be_present)
      expect(call.message.content_attributes['data']).to include('status' => 'in-progress')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with([agent.pubsub_token], 'voice_call.outbound_accepted',
                                                                 hash_including(id: call.id)).once
    end

    it 'says why it was not answered' do
      expect(finish('ENDED', 'BUSY')).to have_attributes(status: 'no-answer', end_reason: 'contact_busy')
    end

    it 'says when Telegram does not allow it' do
      expect(finish('FAILED', 'NOT_ALLOWED')).to have_attributes(status: 'failed', end_reason: 'contact_not_allowed')
    end

    it 'was not answered when the gateway gives no reason or is away' do
      stub_request(:get, gateway_api("calls/#{call_id}")).to_raise(Errno::ECONNREFUSED)
      handle('call.state', state: 'ENDED')

      expect(call).to have_attributes(status: 'no-answer', end_reason: 'not_answered')
    end

    it 'names the time limit instead of the contact' do
      handle('call.state', state: 'ACTIVE')

      expect(finish('ENDED', 'TIME_LIMIT')).to have_attributes(status: 'completed', end_reason: 'time_limit')
    end
  end

  it 'attaches the finished recording to the call' do
    ring
    stub_request(:get, gateway_api("calls/#{call_id}/recording")).to_return(status: 200, body: 'RIFF-audio')
    perform_enqueued_jobs(only: Calling::Telegram::RecordingJob) { handle('recording.state', status: 'READY') }

    expect(call.recording.download).to eq('RIFF-audio')
    expect(call.message.reload.content_attributes['data']['recording_url']).to be_present
  end

  it 'declines a call every rung agent dismissed' do
    ring
    hangup = stub_gateway(:post, "calls/#{call_id}/hangup")
    Calling::Telegram::AgentCallService.new(call: call, user: agent).dismiss
    Calling::WhatsappRingService.new(call: call.reload).advance(call.ring_state['step'])

    expect(hangup).to have_been_requested
    expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'all_agents_dismissed')
  end
end
