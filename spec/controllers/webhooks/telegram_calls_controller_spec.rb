require 'rails_helper'

RSpec.describe 'Telegram calls webhook', type: :request do
  let(:connection) { create(:calling_telegram_connection) }
  let(:body) { { id: SecureRandom.uuid, type: 'call.incoming', data: { call_id: SecureRandom.uuid } }.to_json }

  def deliver(secret: connection.webhook_secret, timestamp: Time.current.to_i, webhook_id: connection.webhook_id)
    signature = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{body}")
    post "/webhooks/telegram_calls/#{webhook_id}", params: body, headers: {
      'Content-Type' => 'application/json', 'X-Cotorra-Timestamp' => timestamp.to_s, 'X-Cotorra-Signature' => "v1=#{signature}"
    }
  end

  it 'queues a signed event for the connection' do
    deliver

    expect(response).to have_http_status(:ok)
    expect(Calling::Telegram::EventJob).to have_been_enqueued.with(connection, JSON.parse(body))
  end

  context 'when the login of the account changed' do
    let(:body) { { id: SecureRandom.uuid, type: 'account.observed_state', data: { state: 'AWAITING_CODE' } }.to_json }

    it 'queues the event' do
      deliver
      expect(Calling::Telegram::EventJob).to have_been_enqueued.with(connection, JSON.parse(body))
    end
  end

  it 'refuses a wrong signature, an old event and an unknown address' do
    deliver(secret: 'another-secret')
    expect(response).to have_http_status(:unauthorized)

    deliver(timestamp: 10.minutes.ago.to_i)
    expect(response).to have_http_status(:unauthorized)

    deliver(webhook_id: SecureRandom.uuid)
    expect(response).to have_http_status(:not_found)
    expect(Calling::Telegram::EventJob).not_to have_been_enqueued
  end
end
