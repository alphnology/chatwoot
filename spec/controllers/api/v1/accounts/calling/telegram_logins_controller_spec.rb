require 'rails_helper'

RSpec.describe 'Calling Telegram login API', type: :request do
  include VoiceGatewayHelpers

  let(:connection) { create(:calling_telegram_connection, logged_in: false) }
  let(:account) { connection.account }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:attempt_id) { SecureRandom.uuid }
  let(:gateway_path) { "accounts/#{connection.gateway_account_id}" }

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    configure_gateway
  end

  def gateway_login(state: 'AWAITING_CODE', **login)
    stub_gateway(:get, gateway_path, { state: state })
    stub_gateway(:get, "#{gateway_path}/auth", { id: attempt_id, status: 'AWAITING_CODE', error_code: nil, submission_pending: false, **login })
  end

  def request_login(verb, user: admin, **params)
    process(verb, "/api/v1/accounts/#{account.id}/inboxes/#{connection.inbox_id}/telegram_calling/login",
            params: params, headers: user.create_new_auth_token, as: :json)
  end

  it 'tells what the login waits for' do
    gateway_login(error_code: 'INVALID_CODE')
    request_login(:get)

    expect(response.parsed_body).to eq('status' => 'AWAITING_CODE', 'error_code' => 'INVALID_CODE', 'checking' => false, 'code_wait' => 0)
  end

  it 'marks the account logged in once it is' do
    gateway_login(state: 'CONNECTED', status: 'CONNECTED')
    request_login(:get)

    expect(response.parsed_body).to eq('status' => 'CONNECTED')
    expect(connection.reload).to be_logged_in
  end

  it 'asks for a new code after Telegram ended an earlier login' do
    gateway_login(status: 'CONNECTED')
    request_login(:get)
    expect(response.parsed_body).to eq('status' => 'NOT_STARTED', 'code_wait' => 0)

    start = stub_gateway(:post, "#{gateway_path}/auth/start", {}, status: 202)
    request_login(:post)
    expect(start).to have_been_requested
  end

  it 'tells how long to wait before another code' do
    freeze_time
    gateway_login(status: 'FAILED', error_code: 'LOGIN_FAILED', next_request_at: 90.seconds.from_now.iso8601)
    request_login(:get)
    expect(response.parsed_body).to include('status' => 'FAILED', 'code_wait' => 90)

    gateway_login(status: 'FAILED', next_request_at: 1.minute.ago.iso8601)
    request_login(:get)
    expect(response.parsed_body['code_wait']).to eq(0)
  end

  it 'explains that codes can only be asked for now and then' do
    stub_gateway(:post, "#{gateway_path}/auth/start", { error: { message: 'cooldown' } }, status: 429)
    request_login(:post)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['message']).to include('5 minutes')
  end

  it 'passes the code and the password on, without logging them' do
    gateway_login(submission_pending: true)
    code = stub_gateway(:post, "#{gateway_path}/auth/code", {}, status: 202)
    password = stub_gateway(:post, "#{gateway_path}/auth/password", {}, status: 202)

    request_login(:patch, login_code: '98765')
    expect(code.with(body: { attempt_id: attempt_id, code: '98765' })).to have_been_requested
    expect(response.parsed_body['checking']).to be(true)
    expect(request.filtered_parameters['login_code']).to eq('[FILTERED]')

    request_login(:patch, password: 'two-step-secret')
    expect(password.with(body: { attempt_id: attempt_id, password: 'two-step-secret' })).to have_been_requested
    expect(request.filtered_parameters['password']).to eq('[FILTERED]')
  end

  it 'is only for administrators, and for inboxes with an account' do
    request_login(:get, user: create(:user, account: account, role: :agent))
    expect(response).to have_http_status(:unauthorized)

    connection.delete
    request_login(:get)
    expect(response).to have_http_status(:not_found)
  end
end
