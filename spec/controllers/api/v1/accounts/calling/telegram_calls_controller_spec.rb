require 'rails_helper'

RSpec.describe 'Calling Telegram calls API', type: :request do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection) }
  let(:inbox) { connection.inbox }
  let(:account) { inbox.account }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:other_agent) { create(:user, account: account, role: :agent) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call,
                     content_attributes: { data: { status: 'ringing', ring_user_ids: [agent.id, other_agent.id], dismissed_user_ids: [] } })
  end
  let(:call) do
    create(:calling_call, conversation: conversation, message: message, provider: :telegram, provider_call_id: SecureRandom.uuid,
                          meta: { 'gateway_recording' => true })
  end
  let(:gateway_path) { "calls/#{call.provider_call_id}" }

  around { |example| with_modified_env(TELEGRAM_CALLING_GATEWAY_URL: VoiceGatewayHelpers::GATEWAY_URL) { example.run } }

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    [agent, other_agent].each { |user| create(:inbox_member, inbox: inbox, user: user) }
    stub_gateway(:get, gateway_path, gateway_call(call.provider_call_id))
  end

  def act(action, user: agent, **params)
    post "/api/v1/accounts/#{account.id}/telegram_calls/#{call.id}/#{action}", params: params, headers: user.create_new_auth_token, as: :json
  end

  describe 'accept' do
    let!(:answer) { stub_gateway(:post, "#{gateway_path}/answer") }

    it 'answers at the gateway, connects the browser and returns the gateway answer' do
      browser = stub_gateway(:post, "#{gateway_path}/browser-audio", { type: 'answer', sdp: 'v=0 answer' })
      act(:accept, sdp_offer: 'v=0 offer')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('id' => call.id, 'status' => 'in-progress', 'sdp_answer' => 'v=0 answer')
      expect(answer.with(body: { browser_audio: true, record: true, recording_consent_confirmed: true }, headers: { 'If-Match' => '"2"' }))
        .to have_been_requested
      expect(browser.with(body: { type: 'offer', sdp: 'v=0 offer' })).to have_been_requested
      expect(call.reload).to have_attributes(status: 'in-progress', accepted_by_agent_id: agent.id, started_at: be_present)
    end

    it 'does not record when the inbox did not when the call came in' do
      call.update!(meta: { 'gateway_recording' => false })
      stub_gateway(:post, "#{gateway_path}/browser-audio", { sdp: 'v=0 answer' })
      act(:accept, sdp_offer: 'v=0 offer')

      expect(answer.with(body: { browser_audio: true, record: false, recording_consent_confirmed: false })).to have_been_requested
    end

    it 'refuses a second agent' do
      call.update!(accepted_by_agent: other_agent)
      act(:accept, sdp_offer: 'v=0 offer')

      expect(response).to have_http_status(:conflict)
      expect(answer).not_to have_been_requested
    end

    it 'keeps the call ringing when the gateway refuses to answer' do
      stub_gateway(:post, "#{gateway_path}/answer", { error: { message: 'call cannot be answered' } }, status: 409)
      act(:accept, sdp_offer: 'v=0 offer')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('call cannot be answered')
      expect(call.reload).to have_attributes(status: 'ringing', accepted_by_agent_id: nil)
    end

    it 'hangs up when the browser cannot be connected' do
      stub_gateway(:post, "#{gateway_path}/browser-audio", { error: { message: 'invalid offer' } }, status: 422)
      hangup = stub_gateway(:post, "#{gateway_path}/hangup")
      act(:accept, sdp_offer: 'broken')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(hangup).to have_been_requested
      expect(call.reload.status).to eq('failed')
    end
  end

  it 'declines a call for everyone' do
    hangup = stub_gateway(:post, "#{gateway_path}/hangup")
    act(:reject)

    expect(hangup).to have_been_requested
    expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'agent_rejected')
  end

  it 'lets only the agent on the call hang up, again if the call moved on meanwhile' do
    call.update!(status: 'in-progress', started_at: 10.seconds.ago, accepted_by_agent: agent)
    hangup = stub_request(:post, gateway_api("#{gateway_path}/hangup")).to_return({ status: 412 }, { status: 200 })
    act(:terminate, user: other_agent)
    expect(response).to have_http_status(:conflict)

    act(:terminate)
    expect(response).to have_http_status(:ok)
    expect(hangup).to have_been_requested.twice
    expect(call.reload).to have_attributes(status: 'completed', end_reason: 'agent_ended')
  end

  it 'reports a gateway that is down' do
    stub_request(:get, gateway_api(gateway_path)).to_raise(Errno::ECONNREFUSED)
    act(:accept, sdp_offer: 'v=0 offer')

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to eq(I18n.t('errors.telegram_calls.gateway_unreachable'))
  end

  it 'does not serve calls of other providers' do
    call.update!(provider: :whatsapp)
    act(:dismiss)

    expect(response).to have_http_status(:not_found)
  end
end
