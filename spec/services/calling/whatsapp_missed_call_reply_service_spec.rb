require 'rails_helper'

RSpec.describe Calling::WhatsappMissedCallReplyService do
  let(:account) { create(:account) }
  let(:missed_call_settings) { { 'missed_call_message_enabled' => true, 'missed_call_message' => 'Sorry we missed your call, reply here' } }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud',
                              provider_config: { 'calling_enabled' => true }.merge(missed_call_settings),
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let!(:voice_message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call)
  end
  let(:call) { create(:calling_call, conversation: conversation, message: voice_message, status: 'no-answer', end_reason: 'not_answered') }

  def perform
    described_class.new(call: call).perform
  end

  def missed_call_messages
    conversation.messages.where(message_type: :template)
  end

  it 'sends the missed-call message once through the conversation' do
    perform
    perform

    expect(missed_call_messages.count).to eq(1)
    expect(missed_call_messages.last).to have_attributes(content: 'Sorry we missed your call, reply here', sender: nil)
    expect(missed_call_messages.last.additional_attributes).to include('missed_call_message' => true)
    expect(SendReplyJob).to have_been_enqueued.with(missed_call_messages.last.id)
  end

  context 'when the inbox keeps the default text' do
    let(:missed_call_settings) { { 'missed_call_message_enabled' => true, 'missed_call_message' => nil } }

    it 'sends the text the Calls tab shows' do
      perform

      expect(missed_call_messages.last.content).to eq("Sorry we missed your call. Reply here and we'll get back to you as soon as we can.")
    end
  end

  context 'when the inbox does not send one' do
    let(:missed_call_settings) { { 'missed_call_message_enabled' => false, 'missed_call_message' => 'Sorry' } }

    it 'sends nothing' do
      expect { perform }.not_to change(missed_call_messages, :count)
    end
  end

  it 'sends nothing outside the WhatsApp messaging window' do
    voice_message.update!(created_at: 25.hours.ago)

    expect { perform }.not_to change(missed_call_messages, :count)
  end

  it 'sends nothing for a call an agent declined or answered' do
    call.update!(status: 'rejected', end_reason: 'agent_rejected')

    expect { perform }.not_to change(missed_call_messages, :count)
  end

  it 'sends nothing for an unanswered call the business placed' do
    call.update!(direction: :outgoing)

    expect { perform }.not_to change(missed_call_messages, :count)
  end
end
