require 'rails_helper'

RSpec.describe 'Calling Telegram calls API: calls to contacts', type: :request do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection) }
  let(:inbox) { connection.inbox }
  let(:account) { inbox.account }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:contact) do
    create(:contact, account: account, identifier: 'telegram:777001', additional_attributes: { 'social_telegram_user_name' => 'anap' })
  end
  let(:contact_inbox) { create(:contact_inbox, inbox: inbox, contact: contact, source_id: '777001') }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:call) { Calling::Call.telegram.last }
  let(:place_url) { gateway_api("accounts/#{connection.gateway_account_id}/calls") }
  let(:gateway_calls) { %r{\A#{Regexp.escape(gateway_api('calls'))}/[0-9a-f-]{36}} }

  before do
    configure_gateway
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    account.enable_features!('telegram_calls')
    create(:inbox_member, inbox: inbox, user: agent)
    stub_request(:post, place_url).to_return(json_response(201, { state: 'CONNECTING' }))
    stub_request(:post, %r{#{gateway_calls.source}/browser-audio\z}).to_return(json_response(200, { sdp: 'v=0 answer' }))
  end

  def json_response(status, body)
    { status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def stub_state(**attributes)
    stub_request(:get, /#{gateway_calls.source}\z/).to_return(json_response(200, { revision: 3, **attributes }))
  end

  def initiate(**params)
    post "/api/v1/accounts/#{account.id}/telegram_calls/initiate", params: { sdp_offer: 'v=0 offer', **params },
                                                                   headers: agent.create_new_auth_token, as: :json
  end

  it 'calls the contact of a conversation and connects the browser' do
    initiate(conversation_id: conversation.display_id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('id' => call.id, 'call_id' => call.provider_call_id, 'status' => 'ringing',
                                       'conversation_id' => conversation.display_id, 'sdp_answer' => 'v=0 answer')
    expect(a_request(:post, place_url).with(body: { id: call.provider_call_id, telegram_user_id: 777_001, username: 'anap', browser_audio: true,
                                                    record: false, recording_consent_confirmed: false })).to have_been_made
    expect(call).to have_attributes(direction: 'outgoing', status: 'ringing', accepted_by_agent_id: agent.id)
    expect(call.message).to have_attributes(message_type: 'outgoing', content_type: 'voice_call', content: 'Telegram Call', sender: agent)
    expect(conversation.reload.assignee).to eq(agent)
  end

  it 'calls a contact known from another inbox in a new conversation of the agent' do
    initiate(contact_id: contact.id, inbox_id: inbox.id)

    expect(response).to have_http_status(:ok)
    expect(call.conversation).to have_attributes(contact: contact, assignee: agent)
    expect(call.conversation.contact_inbox.source_id).to eq('777001')
  end

  it 'refuses a contact who is not known at Telegram' do
    initiate(contact_id: create(:contact, account: account, phone_number: '+15550100123').id, inbox_id: inbox.id)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to eq(I18n.t('errors.telegram_calls.unknown_contact'))
    expect(a_request(:post, place_url)).not_to have_been_made
  end

  it 'leaves no call behind and says when the hourly limit is reached' do
    stub_request(:post, place_url).to_return(json_response(429, { error: { message: 'limit' } }))
    stub_request(:get, /#{gateway_calls.source}\z/).to_return(status: 404)
    initiate(conversation_id: conversation.display_id)

    expect(response.parsed_body['error']).to eq(I18n.t('errors.telegram_calls.too_many_calls'))
    expect(Calling::Call.count).to eq(0)
    expect(conversation.messages.count).to eq(0)
  end

  it 'says why Telegram refused the call before the browser was connected' do
    stub_request(:post, %r{#{gateway_calls.source}/browser-audio\z}).to_return(json_response(409, { error: { message: 'call ended' } }))
    stub_state(state: 'FAILED', end_reason: 'NOT_ALLOWED')
    initiate(conversation_id: conversation.display_id)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to eq(I18n.t('errors.telegram_calls.contact_not_allowed'))
  end

  it 'reports a call that ended while the browser was connecting, and keeps it in the conversation' do
    stub_request(:post, %r{#{gateway_calls.source}/browser-audio\z}).to_return do
      Calling::Call.telegram.last.update!(status: 'failed', end_reason: 'contact_unknown')
      json_response(200, { sdp: 'v=0 answer' })
    end
    initiate(conversation_id: conversation.display_id)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to eq(I18n.t('errors.telegram_calls.contact_unknown'))
    expect(call.message.content_attributes['data']).to include('status' => 'failed', 'end_reason' => 'contact_unknown')
  end

  it 'hangs up when the browser cannot be connected' do
    stub_request(:post, %r{#{gateway_calls.source}/browser-audio\z}).to_return(json_response(422, { error: { message: 'invalid offer' } }))
    stub_state(state: 'CONNECTING')
    hangup = stub_request(:post, %r{#{gateway_calls.source}/hangup\z}).to_return(status: 200)
    initiate(conversation_id: conversation.display_id)

    expect(response.parsed_body['error']).to eq('invalid offer')
    expect(hangup).to have_been_requested
    expect(Calling::Call.count).to eq(0)
  end

  it 'is not available when the feature is off for the account' do
    account.disable_features!('telegram_calls')
    initiate(conversation_id: conversation.display_id)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(a_request(:post, place_url)).not_to have_been_made
  end
end
