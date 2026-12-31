require 'rails_helper'

RSpec.describe Calling::WhatsappWebhookJob do
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:inbox) { channel.inbox }
  let(:call_payload) { { id: 'wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh', from: '16315553602', event: 'connect', direction: 'USER_INITIATED' } }
  let(:value) { { messaging_product: 'whatsapp', calls: [call_payload] }.with_indifferent_access }
  let(:service) { instance_double(Calling::WhatsappConnectService, perform: nil) }

  it 'is queued on the high queue' do
    expect { described_class.perform_later(inbox, value) }.to have_enqueued_job(described_class).on_queue('high')
  end

  it 'hands a user-initiated connect to the connect service under the call lock' do
    allow(Calling::WhatsappConnectService).to receive(:new).and_return(service)
    lock_manager = instance_double(Redis::LockManager, lock: true, unlock: true)
    allow(Redis::LockManager).to receive(:new).and_return(lock_manager)

    described_class.perform_now(inbox, value)

    expect(Calling::WhatsappConnectService).to have_received(:new).with(inbox: inbox, value: value, call_payload: value[:calls][0])
    expect(service).to have_received(:perform)
    expect(lock_manager).to have_received(:lock).with("CALLING_WHATSAPP_CALL_LOCK::#{inbox.id}::wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh", 15.seconds)
  end

  it 'hands a terminate to the terminate service' do
    terminate_service = instance_double(Calling::WhatsappTerminateService, perform: nil)
    allow(Calling::WhatsappTerminateService).to receive(:new).and_return(terminate_service)
    value[:calls][0][:event] = 'terminate'

    described_class.perform_now(inbox, value)

    expect(terminate_service).to have_received(:perform)
  end

  it 'hands a business-initiated connect to the outbound connect service' do
    outbound_service = instance_double(Calling::WhatsappOutboundConnectService, perform: nil)
    allow(Calling::WhatsappOutboundConnectService).to receive(:new).and_return(outbound_service)
    allow(Calling::WhatsappConnectService).to receive(:new)
    value[:calls][0][:direction] = 'BUSINESS_INITIATED'

    described_class.perform_now(inbox, value)

    expect(outbound_service).to have_received(:perform)
    expect(Calling::WhatsappConnectService).not_to have_received(:new)
  end

  it 'hands each call status to the status service under the call lock' do
    status_service = instance_double(Calling::WhatsappCallStatusService, perform: nil)
    allow(Calling::WhatsappCallStatusService).to receive(:new).and_return(status_service)
    lock_manager = instance_double(Redis::LockManager, lock: true, unlock: true)
    allow(Redis::LockManager).to receive(:new).and_return(lock_manager)
    status_value = { messaging_product: 'whatsapp', statuses: [{ id: 'wacid.ABGGFjFVU2AfAgo6V', type: 'call', status: 'RINGING' }] }
                   .with_indifferent_access

    described_class.perform_now(inbox, status_value)

    expect(Calling::WhatsappCallStatusService).to have_received(:new).with(inbox: inbox, status_payload: status_value[:statuses][0])
    expect(lock_manager).to have_received(:lock).with("CALLING_WHATSAPP_CALL_LOCK::#{inbox.id}::wacid.ABGGFjFVU2AfAgo6V", 15.seconds)
  end

  # Meta's webhooks of one business-initiated call, in the orders they can be processed
  describe 'a business-initiated call' do
    let(:agent) { create(:user, account: inbox.account, role: :agent) }
    let(:meta_call_id) { 'wacid.HBgLMTIxODU1NTI4MjgVAgARGCAyODRQIAFRoA' }
    let(:conversation) { create(:conversation, account: inbox.account, inbox: inbox) }
    let(:message) do
      create(:message, conversation: conversation, account: inbox.account, inbox: inbox, message_type: :outgoing, content_type: :voice_call,
                       sender: agent, content_attributes: { data: { status: 'ringing', direction: 'outbound' } })
    end
    let!(:call) do
      create(:calling_call, conversation: conversation, message: message, direction: :outgoing, accepted_by_agent: agent,
                            provider_call_id: meta_call_id)
    end
    let(:connect) do
      { calls: [{ id: meta_call_id, event: 'connect', direction: 'BUSINESS_INITIATED', biz_opaque_callback_data: call.id.to_s,
                  session: { sdp_type: 'answer', sdp: 'v=0 answer' } }] }
    end
    let(:terminate) do
      { calls: [{ id: meta_call_id, event: 'terminate', direction: 'BUSINESS_INITIATED', biz_opaque_callback_data: call.id.to_s,
                  timestamp: '1749197480', status: 'COMPLETED' }] }
    end
    let(:answered_terminate) do
      { calls: [terminate[:calls][0].merge(start_time: '1749197000', end_time: '1749197480', duration: 480)] }
    end

    def call_status(status)
      { statuses: [{ id: meta_call_id, type: 'call', status: status, timestamp: '1749197000', biz_opaque_callback_data: call.id.to_s }] }
    end

    def deliver(*events)
      events.each { |event| described_class.perform_now(inbox, event.merge(messaging_product: 'whatsapp').with_indifferent_access) }
    end

    before { create(:inbox_member, inbox: inbox, user: agent) }

    it 'connects, rings, is answered and completes' do
      deliver(connect, call_status('RINGING'), call_status('ACCEPTED'), answered_terminate)

      expect(call.reload).to have_attributes(status: 'completed', end_reason: 'contact_ended', duration_seconds: 480)
      %w[voice_call.outbound_connected voice_call.outbound_accepted voice_call.ended].each do |event|
        expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, event, anything)
      end
    end

    it 'is declined when REJECTED is processed before its terminate' do
      deliver(connect, call_status('RINGING'), call_status('REJECTED'), terminate)

      expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'contact_rejected')
      expect(message.reload.content_attributes['data']).to include('status' => 'rejected')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', anything).once
    end

    it 'is declined when its terminate is processed before REJECTED' do
      deliver(connect, call_status('RINGING'), terminate, call_status('REJECTED'))

      expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'contact_rejected', started_at: nil)
      expect(message.reload.content_attributes['data']).to include('status' => 'rejected', 'end_reason' => 'contact_rejected')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', anything).once
    end

    it 'keeps a cancelled call cancelled when a late REJECTED arrives' do
      call.update!(status: 'no-answer', end_reason: 'agent_cancelled')

      deliver(terminate, call_status('REJECTED'))

      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'agent_cancelled')
    end

    it 'ends unanswered as no-answer' do
      deliver(connect, call_status('RINGING'), terminate)

      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'not_answered')
    end

    it 'takes statuses processed before the connect' do
      deliver(call_status('RINGING'), call_status('ACCEPTED'), connect)

      expect(call.reload.status).to eq('in-progress')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with([agent.pubsub_token], 'voice_call.outbound_connected',
                                                                 hash_including(sdp_answer: 'v=0 answer'))
    end

    it 'does not answer a call whose terminate was processed before the connect' do
      deliver(terminate, connect)

      expect(call.reload.status).to eq('no-answer')
      expect(ActionCableBroadcastJob).not_to have_been_enqueued.with(anything, 'voice_call.outbound_connected', anything)
    end
  end

  it 'retries while another event of the same call holds the lock' do
    allow(Calling::WhatsappConnectService).to receive(:new)
    allow(Redis::LockManager).to receive(:new).and_return(instance_double(Redis::LockManager, lock: false))

    expect { described_class.perform_now(inbox, value) }.to have_enqueued_job(described_class)
    expect(Calling::WhatsappConnectService).not_to have_received(:new)
  end

  it 'ignores inboxes that cannot call' do
    allow(Calling::WhatsappConnectService).to receive(:new)
    dialog_inbox = create(:channel_whatsapp, provider: 'default', sync_templates: false, validate_provider_config: false).inbox

    described_class.perform_now(dialog_inbox, value)

    expect(Calling::WhatsappConnectService).not_to have_received(:new)
  end
end
