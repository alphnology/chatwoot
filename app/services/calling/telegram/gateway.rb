# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): client of the Telegram voice gateway
# (Cotorra, docs/api.md there). This is the only code that knows its API. The gateway's address is set for the
# whole installation, so an account administrator can't point the server at other hosts.
class Calling::Telegram::Gateway
  class Error < Calling::ProviderError
    attr_reader :http_status

    def initialize(message, http_status: nil)
      super(message)
      @http_status = http_status
    end
  end

  WEBHOOK_EVENTS = %w[call.incoming call.caller call.state recording.state].freeze
  ENDED_STATES = %w[ENDED REJECTED MISSED FAILED].freeze
  TIMEOUTS = { open_timeout: 3, read_timeout: 10 }.freeze
  DOWNLOAD_TIMEOUTS = { open_timeout: 3, read_timeout: 60 }.freeze
  CONNECTION_ERRORS = [HTTParty::Error, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError].freeze
  STALE_REVISION = 412

  def self.configured?
    ENV['TELEGRAM_CALLING_GATEWAY_URL'].present? && !ChatwootApp.enterprise?
  end

  # Where the gateway sends events; set it when the gateway can't reach FRONTEND_URL
  def self.webhook_url(webhook_id)
    base = ENV['TELEGRAM_CALLING_WEBHOOK_BASE_URL'].presence || ENV.fetch('FRONTEND_URL')
    "#{base.chomp('/')}/webhooks/telegram_calls/#{webhook_id}"
  end

  pattr_initialize [:api_token!]

  def accounts
    request(:get, 'accounts').fetch('items')
  end

  def call(call_id)
    request(:get, "calls/#{call_id}")
  end

  # Answers the call for a person who talks from a browser, who must then connect within a few seconds
  def answer(call_id, record:)
    body = { browser_audio: true, record: record, recording_consent_confirmed: record }
    request(:post, "calls/#{call_id}/answer", body: body, revision: call(call_id)['revision'])
  end

  # Takes the browser's WebRTC offer and returns the gateway's answer
  def connect_browser(call_id, sdp_offer)
    request(:post, "calls/#{call_id}/browser-audio", body: { type: 'offer', sdp: sdp_offer }).fetch('sdp')
  end

  # Declines a ringing call or hangs up an answered one. The call can move on between the two requests.
  def terminate(call_id)
    attempts ||= 0
    current = call(call_id)
    return if ENDED_STATES.include?(current['state'])

    request(:post, "calls/#{call_id}/hangup", body: {}, revision: current['revision'])
  rescue Error => e
    raise unless e.http_status == STALE_REVISION && (attempts += 1) < 3

    retry
  end
  alias reject terminate

  # Writes the call's WAV recording to an IO
  def download_recording(call_id, output)
    response = HTTParty.get(url("calls/#{call_id}/recording"), headers: headers, stream_body: true, **DOWNLOAD_TIMEOUTS) do |fragment|
      output.write(fragment) if fragment.code == 200
    end
    raise Error.new("The recording is not available (HTTP #{response.code})", http_status: response.code) unless response.code == 200
  rescue *CONNECTION_ERRORS => e
    raise unreachable(e)
  end

  def create_webhook(webhook_id:, secret:, gateway_account_id:)
    request(:post, 'webhooks', body: {
              id: webhook_id, name: 'Chatwoot calls', url: self.class.webhook_url(webhook_id), secret: secret,
              events: WEBHOOK_EVENTS, accounts: [gateway_account_id], enabled: true
            })
  end

  def delete_webhook(webhook_id)
    revision = request(:get, "webhooks/#{webhook_id}")['revision']
    request(:delete, "webhooks/#{webhook_id}", revision: revision)
  rescue Error => e
    raise unless e.http_status == 404
  end

  private

  def request(verb, path, body: nil, revision: nil)
    options = { headers: headers(revision), **TIMEOUTS }
    options[:body] = body.to_json if body
    response = HTTParty.public_send(verb, url(path), options)
    parsed = response.parsed_response
    return parsed if response.success?

    raise Error.new((parsed.is_a?(Hash) && parsed.dig('error', 'message')) || "HTTP #{response.code}", http_status: response.code)
  rescue *CONNECTION_ERRORS => e
    raise unreachable(e)
  end

  # The gateway names the call state a change applies to in If-Match
  def headers(revision = nil)
    headers = { 'Authorization' => "Bearer #{api_token}", 'Content-Type' => 'application/json' }
    headers['If-Match'] = "\"#{revision}\"" if revision
    headers
  end

  def url(path)
    "#{ENV.fetch('TELEGRAM_CALLING_GATEWAY_URL').chomp('/')}/api/v1/#{path}"
  end

  def unreachable(error)
    Rails.logger.warn("[TELEGRAM CALL] the voice gateway can't be reached: #{error.class}")
    Error.new(I18n.t('errors.telegram_calls.gateway_unreachable'))
  end
end
