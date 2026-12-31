# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): receives the voice gateway's signed events for
# the inbox its URL names (Calling::Telegram::ConnectionService).
class Webhooks::TelegramCallsController < ActionController::API
  TIMESTAMP_TOLERANCE = 5.minutes

  before_action :fetch_connection
  before_action :verify_signature

  def process_payload
    event = JSON.parse(request.raw_post)
    Calling::Telegram::EventJob.perform_later(@connection, event) if handled?(event)
    head :ok
  end

  private

  def handled?(event)
    event['type'] == Calling::Telegram::Gateway::LOGIN_EVENT || event.dig('data', 'call_id').present?
  end

  def fetch_connection
    @connection = Calling::TelegramConnection.find_by(webhook_id: params[:webhook_id])
    head :not_found if @connection.blank?
  end

  def verify_signature
    timestamp = request.headers['X-Cotorra-Timestamp'].to_s
    digest = OpenSSL::HMAC.hexdigest('SHA256', @connection.webhook_secret, "#{timestamp}.#{request.raw_post}")
    signed = ActiveSupport::SecurityUtils.secure_compare("v1=#{digest}", request.headers['X-Cotorra-Signature'].to_s)
    head :unauthorized unless signed && (Time.current.to_i - timestamp.to_i).abs <= TIMESTAMP_TOLERANCE
  end
end
