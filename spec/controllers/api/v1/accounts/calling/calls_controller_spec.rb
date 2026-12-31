require 'rails_helper'

RSpec.describe 'Calling calls API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:other_inbox) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false).inbox
  end
  let(:contact) { create(:contact, account: account, name: 'Pablo Morales', phone_number: '+16315553602') }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact) }
  let(:url) { "/api/v1/accounts/#{account.id}/calls" }

  before { create(:inbox_member, inbox: inbox, user: agent) }

  def call_in(target_inbox = inbox, **attributes)
    create(:calling_call, conversation: create(:conversation, account: account, inbox: target_inbox), **attributes)
  end

  def index(params = {}, user = agent)
    get url, params: params, headers: user.create_new_auth_token, as: :json
    response.parsed_body
  end

  it 'lists the calls of the inbox newest first with what the Calls page shows' do
    older = travel_to(2.hours.ago) { call_in }
    answered = create(:calling_call, conversation: conversation, direction: :outgoing, status: 'completed', accepted_by_agent: agent,
                                     duration_seconds: 42)

    body = index

    expect(response).to have_http_status(:ok)
    expect(body['payload'].pluck('id')).to eq([answered.id, older.id])
    expect(body['payload'].first).to include(
      'call_id' => answered.provider_call_id, 'provider' => 'whatsapp', 'direction' => 'outbound', 'status' => 'completed',
      'duration_seconds' => 42, 'created_at' => answered.created_at.to_i, 'recording_url' => nil,
      'contact' => include('name' => 'Pablo Morales', 'phone_number' => '+16315553602'),
      'agent' => include('id' => agent.id, 'name' => agent.available_name),
      'inbox' => include('id' => inbox.id, 'name' => inbox.name, 'channel_type' => 'Channel::Whatsapp'),
      'conversation' => include('display_id' => conversation.display_id)
    )
    expect(body['payload'].second['direction']).to eq('inbound')
    expect(body['meta']).to eq('count' => 2, 'current_page' => 1, 'total_pages' => 1)
  end

  it 'shows an agent only the calls of their inboxes and an administrator every call of the account' do
    own_call = call_in
    other_call = call_in(other_inbox)
    create(:calling_call)

    expect(index['payload'].pluck('id')).to eq([own_call.id])
    expect(index({}, admin)['payload'].pluck('id')).to contain_exactly(own_call.id, other_call.id)
  end

  it 'filters by status, direction, inbox and agent' do
    missed = call_in(status: 'no-answer')
    call_in(status: 'no-answer', direction: :outgoing)
    picked = call_in(status: 'completed', accepted_by_agent: agent)
    other = call_in(other_inbox, status: 'completed')

    expect(index(status: 'no-answer', direction: 'inbound')['payload'].pluck('id')).to eq([missed.id])
    expect(index(agent_id: agent.id)['payload'].pluck('id')).to eq([picked.id])
    expect(index({ inbox_id: other_inbox.id }, admin)['payload'].pluck('id')).to eq([other.id])
  end

  it 'returns the ringing inbound calls the dashboard restores after a reload' do
    ringing = call_in(status: 'ringing')
    call_in(status: 'ringing', direction: :outgoing)
    call_in(status: 'completed')

    body = index(status: 'ringing', direction: 'inbound', page: 1)

    expect(body['payload'].pluck('id')).to eq([ringing.id])
    expect(body['payload'].first).to include('call_id' => ringing.provider_call_id, 'agent' => nil)
  end

  it 'pages 25 calls at a time' do
    create_list(:calling_call, 26, conversation: conversation)

    expect(index['payload'].size).to eq(25)
    second_page = index(page: 2)
    expect(second_page['payload'].size).to eq(1)
    expect(second_page['meta']).to eq('count' => 26, 'current_page' => 2, 'total_pages' => 2)
  end

  it 'returns 422 for an unknown filter value' do
    index(status: 'busy')

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'requires a signed in user' do
    get url, as: :json

    expect(response).to have_http_status(:unauthorized)
  end
end
