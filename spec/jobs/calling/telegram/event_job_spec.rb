require 'rails_helper'

RSpec.describe Calling::Telegram::EventJob do
  let(:connection) { create(:calling_telegram_connection) }
  let(:service) { instance_double(Calling::Telegram::EventService, perform: nil) }
  let(:lock_key) { format(Calling::WhatsappWebhookJob::LOCK_KEY, inbox_id: connection.inbox_id, call_id: 'call-1') }

  before do
    allow(Calling::Telegram::EventService).to receive(:new).and_return(service)
    Redis::LockManager.new.lock(lock_key, 10)
  end

  after { Redis::LockManager.new.unlock(lock_key) }

  def handle(type)
    described_class.new.perform(connection, { 'type' => type, 'data' => { 'call_id' => 'call-1' } })
  end

  it 'waits for another event of the call' do
    expect { handle('call.state') }.to raise_error(MutexApplicationJob::LockAcquisitionError)
    expect(service).not_to have_received(:perform)
  end

  it 'takes a recording event at once, as it leaves the call as it is' do
    handle('recording.state')
    expect(service).to have_received(:perform)
  end
end
