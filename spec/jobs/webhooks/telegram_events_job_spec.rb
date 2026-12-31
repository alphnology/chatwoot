require 'rails_helper'

RSpec.describe Webhooks::TelegramEventsJob do
  subject(:job) { described_class.perform_later(params) }

  let!(:telegram_channel) { create(:channel_telegram) }
  let!(:params) { { :bot_token => telegram_channel.bot_token, 'telegram' => { test: 'test' } } }

  it 'enqueues the job' do
    expect { job }.to have_enqueued_job(described_class)
      .with(params)
      .on_queue('default')
  end

  context 'when invalid params' do
    it 'returns nil when no bot_token' do
      expect(described_class.perform_now({})).to be_nil
    end

    it 'logs a warning when channel is not found' do
      expect(Rails.logger).to receive(:warn).with('Telegram event discarded: Channel not found for bot_token: invalid')
      described_class.perform_now({ bot_token: 'invalid' })
    end
  end

  context 'when valid params' do
    it 'calls Telegram::IncomingMessageService' do
      process_service = double
      allow(Telegram::IncomingMessageService).to receive(:new).and_return(process_service)
      allow(process_service).to receive(:perform)
      expect(Telegram::IncomingMessageService).to receive(:new).with(inbox: telegram_channel.inbox,
                                                                     params: params['telegram'].with_indifferent_access)
      expect(process_service).to receive(:perform)
      described_class.perform_now(params.with_indifferent_access)
    end

    it 'logs a warning and does not process events if account is suspended' do
      account = telegram_channel.account
      account.update!(status: :suspended)

      process_service = double
      allow(Telegram::IncomingMessageService).to receive(:new).and_return(process_service)
      allow(process_service).to receive(:perform)

      expect(Rails.logger).to receive(:warn).with("Telegram event discarded: Account #{account.id} is not active for channel #{telegram_channel.id}")
      expect(Telegram::IncomingMessageService).not_to receive(:new)
      described_class.perform_now(params.with_indifferent_access)
    end
  end

  # [ALPHNOLOGY]
  context 'when another message of the chat is being processed' do
    let(:lock) { format(Redis::Alfred::TELEGRAM_MESSAGE_MUTEX, inbox_id: telegram_channel.inbox.id, chat_id: 23) }

    before { Redis::LockManager.new.lock(lock, 30.seconds) }
    after { Redis::LockManager.new.unlock(lock) }

    def deliver(update)
      described_class.perform_now({ bot_token: telegram_channel.bot_token, telegram: update }.with_indifferent_access)
    end

    it 'tries again later, for messages and button presses' do
      expect(Telegram::IncomingMessageService).not_to receive(:new)

      [{ message: { chat: { id: 23 } } }, { callback_query: { message: { chat: { id: 23 } } } }].each do |update|
        expect { deliver(update_id: 1, **update) }.to have_enqueued_job(described_class)
      end
    end

    it 'does not hold up other chats' do
      service = instance_double(Telegram::IncomingMessageService, perform: true)
      allow(Telegram::IncomingMessageService).to receive(:new).and_return(service)
      deliver(update_id: 1, message: { chat: { id: 24 } })

      expect(service).to have_received(:perform)
    end
  end

  context 'when update message params' do
    let!(:params) { { :bot_token => telegram_channel.bot_token, 'telegram' => { edited_message: 'test' } } }

    it 'calls Telegram::UpdateMessageService' do
      process_service = double
      allow(Telegram::UpdateMessageService).to receive(:new).and_return(process_service)
      allow(process_service).to receive(:perform)
      expect(Telegram::UpdateMessageService).to receive(:new).with(inbox: telegram_channel.inbox,
                                                                   params: params['telegram'].with_indifferent_access)
      expect(process_service).to receive(:perform)
      described_class.perform_now(params.with_indifferent_access)
    end
  end
end
