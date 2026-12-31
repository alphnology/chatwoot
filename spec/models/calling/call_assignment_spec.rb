require 'rails_helper'

RSpec.describe Calling::Call do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection) }
  let(:inbox) { connection.inbox }
  let(:account) { inbox.account }
  let(:agents) { create_list(:user, 2, account: account, role: :agent) }
  let(:conversation) { inbox.conversations.last }
  let(:call) { described_class.telegram.last }

  before do
    configure_gateway
    inbox.update!(enable_auto_assignment: true)
    agents.each do |agent|
      create(:inbox_member, inbox: inbox, user: agent)
      bring_online(account, agent)
    end
  end

  def receive_call(state: 'RINGING')
    gateway_call = gateway_call(SecureRandom.uuid, state: state).deep_stringify_keys
    Calling::Telegram::IncomingCallService.new(connection: connection, gateway_call: gateway_call).perform
  end

  def answer(agent)
    call.update!(status: 'in-progress', accepted_by_agent: agent, started_at: Time.current)
  end

  [false, true].each do |assignment_v2|
    context "with#{'out' unless assignment_v2} assignment v2" do
      before do
        account.public_send(assignment_v2 ? :enable_features! : :disable_features!, 'assignment_v2')
        inbox.reload
      end

      it 'is set up as named' do
        expect(inbox.auto_assignment_v2_enabled?).to be(assignment_v2)
      end

      it 'gives the conversation to the agent who answers, and to nobody before' do
        perform_enqueued_jobs(only: AutoAssignment::AssignmentJob) do
          receive_call
          AutoAssignment::AssignmentJob.perform_later(inbox_id: inbox.id)
        end
        expect(conversation.assignee).to be_nil

        answer(agents.last)
        expect(conversation.reload.assignee).to eq(agents.last)
      end

      it 'assigns the conversation of a call nobody answered' do
        receive_call
        expect(conversation.assignee).to be_nil

        perform_enqueued_jobs(only: AutoAssignment::AssignmentJob) { call.update!(status: 'no-answer', end_reason: 'not_answered') }
        expect(agents).to include(conversation.reload.assignee)
      end

      it 'assigns the conversation of a call that had already ended' do
        perform_enqueued_jobs(only: AutoAssignment::AssignmentJob) { receive_call(state: 'MISSED') }
        expect(agents).to include(conversation.assignee)
      end
    end
  end

  it 'holds back a resolved conversation the call reopens' do
    receive_call
    call.update!(status: 'completed')
    inbox.update!(lock_to_single_conversation: true)
    conversation.update!(status: :resolved, assignee: nil)
    receive_call

    expect(inbox.conversations.count).to eq(1)
    expect(conversation.reload).to have_attributes(status: 'open', assignee: nil)
  end

  it 'keeps the assignee of a returning caller when somebody else answers' do
    receive_call
    conversation.update!(assignee: agents.first)
    answer(agents.last)

    expect(conversation.reload.assignee).to eq(agents.first)
  end

  it 'does not assign when auto assignment is off, except to who answers' do
    inbox.update!(enable_auto_assignment: false)
    receive_call(state: 'MISSED')
    expect(conversation.assignee).to be_nil

    receive_call
    answer(agents.first)
    expect(call.conversation.reload.assignee).to eq(agents.first)
  end

  it 'does not hold a conversation back for a call whose end was never reported' do
    receive_call
    expect(described_class.ringing_now).to contain_exactly(call)
    call.update!(created_at: 1.hour.ago)
    expect(described_class.ringing_now).to be_empty
  end
end
