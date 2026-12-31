require 'rails_helper'

RSpec.describe Calling::WhatsappRingRecipients do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:first_agent) { create(:user, account: account, role: :agent) }
  let(:second_agent) { create(:user, account: account, role: :agent) }
  let(:recipients) { described_class.new(conversation: conversation) }

  def bring_online(user)
    OnlineStatusTracker.update_presence(account.id, 'User', user.id)
    OnlineStatusTracker.set_status(account.id, user.id, 'online')
  end

  def answered_call(agent, ended_ago:, status: 'completed', conversation_status: :open)
    other_conversation = create(:conversation, account: account, inbox: inbox, status: conversation_status)
    create(:calling_call, conversation: other_conversation, accepted_by_agent: agent, status: status,
                          started_at: (ended_ago + 60.seconds).ago, duration_seconds: 60)
  end

  before do
    [first_agent, second_agent].each do |agent|
      create(:inbox_member, inbox: inbox, user: agent)
      bring_online(agent)
    end
  end

  it 'rings agents whose last presence ping is less than a minute old' do
    travel 45.seconds do
      expect(recipients.candidate_ids).to contain_exactly(first_agent.id, second_agent.id)
    end
  end

  it 'does not ring agents whose last presence ping is more than a minute old' do
    travel 61.seconds do
      expect(recipients.candidate_ids).to be_empty
    end
  end

  it 'orders available agents longest idle first, agents without a recent answered call first' do
    answered_call(first_agent, ended_ago: 10.minutes)
    third_agent = create(:user, account: account, role: :agent)
    create(:inbox_member, inbox: inbox, user: third_agent)
    bring_online(third_agent)
    answered_call(third_agent, ended_ago: 30.minutes)

    expect(recipients.available_ids).to eq([second_agent.id, third_agent.id, first_agent.id])
  end

  it 'leaves out agents on a call' do
    create(:calling_call, conversation: create(:conversation, account: account, inbox: inbox), accepted_by_agent: first_agent,
                          status: 'in-progress', started_at: 1.minute.ago)

    expect(recipients.candidate_ids).to contain_exactly(first_agent.id, second_agent.id)
    expect(recipients.available_ids).to eq([second_agent.id])
  end

  context 'with a wrap-up time' do
    before { channel.update!(provider_config: channel.provider_config.merge('call_cooldown_seconds' => 120)) }

    it 'leaves out agents whose last call ended within it' do
      answered_call(first_agent, ended_ago: 30.seconds)
      answered_call(second_agent, ended_ago: 5.minutes)

      expect(recipients.available_ids).to eq([second_agent.id])
    end

    it 'ends the wrap-up once the conversation of the call is resolved' do
      answered_call(first_agent, ended_ago: 30.seconds, conversation_status: :resolved)

      expect(recipients.available_ids).to contain_exactly(first_agent.id, second_agent.id)
    end
  end

  it 'leaves out agents who are offline or not taking calls' do
    first_agent.account_users.first.update!(accepts_calls: false)
    OnlineStatusTracker.set_status(account.id, second_agent.id, 'busy')

    expect(recipients.candidate_ids).to be_empty
  end

  describe 'who can open the conversation' do
    let(:team) { create(:team, account: account) }
    let(:team_agent) { create(:user, account: account, role: :agent) }
    let(:administrator) { create(:user, account: account, role: :administrator) }

    before do
      create(:team_member, team: team, user: team_agent)
      bring_online(team_agent)
      bring_online(administrator)
    end

    it 'does not ring an agent outside the inbox whose team does not hold the conversation' do
      expect(recipients.candidate_ids).to contain_exactly(first_agent.id, second_agent.id, administrator.id)
    end

    it "rings a member of the conversation's team" do
      conversation.update!(team: team)

      expect(recipients.candidate_ids).to include(team_agent.id)
    end
  end
end
