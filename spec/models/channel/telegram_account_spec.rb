require 'rails_helper'

RSpec.describe Channel::TelegramAccount do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection) }
  let(:inbox) { connection.inbox }
  let(:conversation) { create(:conversation, account: inbox.account, inbox: inbox) }

  before { configure_gateway }

  it 'takes no replies and marks messages sent another way as failed' do
    message = create(:message, conversation: conversation, account: inbox.account, inbox: inbox, message_type: :outgoing)
    SendReplyJob.perform_now(message.id)

    expect(conversation.can_reply?).to be(false)
    expect(message.reload).to have_attributes(status: 'failed', external_error: 'This inbox only takes calls, so the message was not sent')
  end

  it 'logs its account out of Telegram when the inbox is deleted' do
    stub_gateway(:get, "webhooks/#{connection.webhook_id}", {}, status: 404)
    DeleteObjectJob.perform_now(inbox)

    expect(Calling::Telegram::AccountRemovalJob).to have_been_enqueued.with(connection.gateway_account_id)
    expect(described_class.count).to eq(0)
  end
end
