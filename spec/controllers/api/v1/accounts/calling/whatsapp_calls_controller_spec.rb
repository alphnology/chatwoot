require 'rails_helper'

RSpec.describe 'Calling WhatsApp calls API', type: :request do
  let(:account) { create(:account) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:other_agent) { create(:user, account: account, role: :agent) }
  let(:outsider) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:message) do
    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming, content_type: :voice_call,
                     content_attributes: { data: { status: 'ringing', ring_user_ids: [agent.id, other_agent.id], dismissed_user_ids: [] } })
  end
  let(:call) { create(:calling_call, conversation: conversation, message: message, meta: { 'sdp_offer' => 'v=0 offer' }) }
  let(:calls_url) { 'https://graph.facebook.com/v22.0/123456789/calls' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:graph_success) { { status: 200, body: { success: true }.to_json, headers: json_headers } }
  let(:graph_error) { { status: 400, body: { error: { message: 'Call not found', code: 100 } }.to_json, headers: json_headers } }

  before do
    create(:inbox_member, inbox: inbox, user: agent)
    create(:inbox_member, inbox: inbox, user: other_agent)
  end

  def call_url(action = nil)
    ["/api/v1/accounts/#{account.id}/whatsapp_calls/#{call.id}", action].compact.join('/')
  end

  def stub_call_action(action, response = graph_success)
    stub_request(:post, calls_url).with(body: hash_including('action' => action)).to_return(response)
  end

  describe 'GET /api/v1/accounts/{account.id}/whatsapp_calls/{id}' do
    it 'returns the ringing call with what the agent answers it with' do
      get call_url, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        'id' => call.id, 'call_id' => call.provider_call_id, 'provider' => 'whatsapp', 'status' => 'ringing',
        'conversation_id' => conversation.display_id, 'inbox_id' => inbox.id, 'sdp_offer' => 'v=0 offer',
        'ice_servers' => [{ 'urls' => 'stun:stun.l.google.com:19302' }], 'recording_enabled' => false
      )
    end

    it 'rejects an agent without access to the inbox' do
      get call_url, headers: outsider.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 404 for a call of another account' do
      foreign_call = create(:calling_call)

      get "/api/v1/accounts/#{account.id}/whatsapp_calls/#{foreign_call.id}", headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/accept' do
    it 'pre-accepts and accepts at Meta with the SDP answer, then marks the call in progress' do
      pre_accept = stub_request(:post, calls_url)
                   .with(body: { messaging_product: 'whatsapp', call_id: call.provider_call_id, action: 'pre_accept',
                                 session: { sdp_type: 'answer', sdp: 'v=0 answer' } }.to_json)
                   .to_return(graph_success)
      accept = stub_request(:post, calls_url)
               .with(body: { messaging_product: 'whatsapp', call_id: call.provider_call_id, action: 'accept',
                             session: { sdp_type: 'answer', sdp: 'v=0 answer' } }.to_json)
               .to_return(graph_success)

      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(pre_accept).to have_been_requested
      expect(accept).to have_been_requested
      expect(call.reload).to have_attributes(status: 'in-progress', accepted_by_agent_id: agent.id, started_at: be_present)
      expect(message.reload.content_attributes['data']['status']).to eq('in-progress')
      expect(response.parsed_body).to include('status' => 'in-progress', 'accepted_by_agent_id' => agent.id)
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(
        contain_exactly(agent.pubsub_token, other_agent.pubsub_token), 'voice_call.accepted',
        hash_including(id: call.id, call_id: call.provider_call_id, provider: 'whatsapp', accepted_by_agent_id: agent.id)
      )
    end

    it 'answers with the recording decision taken when the call came in' do
      call.update!(meta: call.meta.merge('recording_enabled' => true))
      stub_request(:post, calls_url).to_return(graph_success)

      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: agent.create_new_auth_token, as: :json

      expect(response.parsed_body['recording_enabled']).to be(true)
    end

    it 'returns 409 when another agent already took the call' do
      call.update!(accepted_by_agent: other_agent)

      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body['error']).to eq("#{other_agent.available_name} is already handling the call.")
      expect(call.reload.accepted_by_agent_id).to eq(other_agent.id)
    end

    it 'returns 409 when the call already ended' do
      call.update!(status: 'no-answer')

      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body['error']).to eq('This call has already ended')
    end

    it 'returns 422 with the Meta message and frees the call for another agent when Meta refuses' do
      stub_call_action('pre_accept', graph_error)

      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('Call not found')
      expect(call.reload).to have_attributes(status: 'ringing', accepted_by_agent_id: nil)
    end

    it 'requires the SDP answer' do
      post call_url(:accept), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(call.reload.status).to eq('ringing')
    end

    it 'rejects an agent without access to the inbox' do
      post call_url(:accept), params: { sdp_answer: 'v=0 answer' }, headers: outsider.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/reject' do
    it 'rejects the call at Meta and ends it for every agent' do
      reject = stub_call_action('reject')

      post call_url(:reject), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(reject).to have_been_requested
      expect(call.reload).to have_attributes(status: 'rejected', end_reason: 'agent_rejected', accepted_by_agent_id: agent.id)
      expect(message.reload.content_attributes['data']).to include('status' => 'rejected', 'end_reason' => 'agent_rejected')
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(
        contain_exactly(agent.pubsub_token, other_agent.pubsub_token), 'voice_call.ended',
        hash_including(id: call.id, call_id: call.provider_call_id, provider: 'whatsapp', status: 'rejected')
      )
    end

    it 'returns 422 and keeps the call ringing when Meta refuses' do
      stub_call_action('reject', graph_error)

      post call_url(:reject), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(call.reload).to have_attributes(status: 'ringing', accepted_by_agent_id: nil)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/dismiss' do
    it 'stops the ring for this agent only, without calling Meta' do
      post call_url(:dismiss), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(call.reload.status).to eq('ringing')
      expect(message.reload.content_attributes['data']).to include('ring_user_ids' => [other_agent.id], 'dismissed_user_ids' => [agent.id])
      expect(a_request(:post, calls_url)).not_to have_been_made
    end

    it 'rejects the call at Meta and records it as missed when the last agent it rang dismisses it' do
      reject_request = stub_call_action('reject')
      post call_url(:dismiss), headers: agent.create_new_auth_token, as: :json
      expect(Calling::WhatsappRingStepJob).not_to have_been_enqueued

      perform_enqueued_jobs(only: Calling::WhatsappRingStepJob) do
        post call_url(:dismiss), headers: other_agent.create_new_auth_token, as: :json
      end

      expect(reject_request).to have_been_requested
      expect(call.reload).to have_attributes(status: 'no-answer', end_reason: 'all_agents_dismissed')
      expect(message.reload.content_attributes['data']).to include('ring_user_ids' => [], 'dismissed_user_ids' => [agent.id, other_agent.id])
    end

    it 'leaves an answered call alone' do
      call.update!(status: 'in-progress', accepted_by_agent: other_agent)

      post call_url(:dismiss), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(message.reload.content_attributes['data']['dismissed_user_ids']).to eq([])
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/terminate' do
    before { call.update!(status: 'in-progress', accepted_by_agent: agent, started_at: 90.seconds.ago) }

    it 'hangs up at Meta and records the call as completed' do
      terminate = stub_call_action('terminate')

      post call_url(:terminate), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(terminate).to have_been_requested
      expect(call.reload).to have_attributes(status: 'completed', end_reason: 'agent_ended')
      expect(call.duration_seconds).to be_within(2).of(90)
      expect(ActionCableBroadcastJob).to have_been_enqueued.with(anything, 'voice_call.ended', hash_including(id: call.id, status: 'completed'))
    end

    it 'returns the call without calling Meta when it already ended' do
      call.update!(status: 'completed', end_reason: 'contact_ended')

      post call_url(:terminate), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['status']).to eq('completed')
      expect(a_request(:post, calls_url)).not_to have_been_made
    end

    it 'returns 409 for an agent who is not on the call' do
      post call_url(:terminate), headers: other_agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:conflict)
      expect(call.reload.status).to eq('in-progress')
    end

    it 'returns 409 for a call nobody answered yet' do
      call.update!(status: 'ringing', accepted_by_agent: nil)

      post call_url(:terminate), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:conflict)
    end

    it 'returns 422 with the Meta message when Meta refuses' do
      stub_call_action('terminate', graph_error)

      post call_url(:terminate), headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq('Call not found')
      expect(call.reload.status).to eq('in-progress')
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/whatsapp_calls/{id}/upload_recording' do
    let(:recording) { Rack::Test::UploadedFile.new(StringIO.new('OggS recording'), 'audio/ogg', original_filename: 'call-recording.ogg') }

    before do
      call.update!(status: 'completed', accepted_by_agent: agent, meta: call.meta.merge('recording_enabled' => true))
    end

    def upload(file = recording, user = agent)
      post call_url(:upload_recording), params: { recording: file }, headers: user.create_new_auth_token
    end

    it "attaches the recording to the call and shows it on the call's message" do
      upload

      expect(response).to have_http_status(:ok)
      expect(call.reload.recording).to be_attached
      expect(call.recording.filename.to_s).to eq('call-recording.ogg')
      expect(response.parsed_body['recording_url']).to eq(call.recording_url)
      expect(message.reload.content_attributes['data']['recording_url']).to eq(call.recording_url)
      expect(message.push_event_data[:call][:recording_url]).to eq(call.recording_url)
    end

    it 'replaces an earlier upload' do
      upload
      first_blob_id = call.reload.recording.blob.id

      upload(Rack::Test::UploadedFile.new(StringIO.new('OggS again'), 'audio/ogg', original_filename: 'call-recording.ogg'))

      expect(response).to have_http_status(:ok)
      expect(call.reload.recording.blob.id).not_to eq(first_blob_id)
      expect(ActiveStorage::Attachment.where(record: call, name: 'recording').count).to eq(1)
    end

    it 'accepts the WebM the browser uploads when it cannot remux' do
      upload(Rack::Test::UploadedFile.new(StringIO.new('webm'), 'audio/webm;codecs=opus', original_filename: 'call-recording.webm'))

      expect(response).to have_http_status(:ok)
    end

    it 'returns 422 when the call was not recorded' do
      call.update!(meta: call.meta.merge('recording_enabled' => false))

      upload

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq(I18n.t('errors.whatsapp.calls.recording_disabled'))
      expect(call.reload.recording).not_to be_attached
    end

    it 'rejects another agent of the inbox' do
      upload(recording, other_agent)

      expect(response).to have_http_status(:forbidden)
      expect(call.reload.recording).not_to be_attached
    end

    it 'returns 422 for a file that is not audio' do
      upload(Rack::Test::UploadedFile.new(StringIO.new('%PDF'), 'application/pdf', original_filename: 'call.pdf'))

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'returns 422 without a file' do
      post call_url(:upload_recording), headers: agent.create_new_auth_token

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['error']).to eq(I18n.t('errors.whatsapp.calls.no_recording'))
    end
  end
end
