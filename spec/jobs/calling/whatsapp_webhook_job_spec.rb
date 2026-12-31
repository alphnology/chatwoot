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

  it 'leaves business-initiated connects and call statuses alone' do
    allow(Calling::WhatsappConnectService).to receive(:new)
    value[:calls][0][:direction] = 'BUSINESS_INITIATED'
    value[:statuses] = [{ id: 'wacid.ABGGFjFVU2AfAgo6V-Hc5eCgK5Gh', type: 'call', status: 'RINGING' }]

    described_class.perform_now(inbox, value)

    expect(Calling::WhatsappConnectService).not_to have_received(:new)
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
