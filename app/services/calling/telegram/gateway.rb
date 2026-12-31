# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): client of the Telegram voice gateway
# (Cotorra, docs/api.md there). This is the only code that knows its API. Its address and token are set for the
# whole installation (Super Admin > Settings > Telegram Calls), so account administrators never handle them.
class Calling::Telegram::Gateway
  class Error < Calling::ProviderError
    attr_reader :http_status

    def initialize(message, http_status: nil)
      super(message)
      @http_status = http_status
    end
  end

  LOGIN_EVENT = 'account.observed_state'.freeze
  WEBHOOK_EVENTS = ['call.incoming', 'call.caller', 'call.state', 'recording.state', LOGIN_EVENT].freeze
  # What the gateway must offer for this integration
  NEEDED_CAPABILITIES = %w[login_api browser_audio webhook_delivery].freeze
  ENDED_STATES = %w[ENDED REJECTED MISSED FAILED].freeze
  TIMEOUTS = { open_timeout: 3, read_timeout: 10 }.freeze
  DOWNLOAD_TIMEOUTS = { open_timeout: 3, read_timeout: 60 }.freeze
  CONNECTION_ERRORS = [HTTParty::Error, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError].freeze
  # Used by VPNs such as Tailscale, and never routed on the internet
  VPN_ADDRESSES = IPAddr.new('100.64.0.0/10')
  UNAUTHORIZED = 401
  STALE_REVISION = 412
  FORBIDDEN = 403
  NOT_FOUND = 404
  TOO_MANY_REQUESTS = 429

  def self.configured?
    !ChatwootApp.enterprise? && setting('GATEWAY_URL').present? && setting('GATEWAY_TOKEN').present?
  end

  def self.setting(name)
    GlobalConfig.get_value("TELEGRAM_CALLING_#{name}")
  end

  # Where the gateway sends events; set it when the gateway can't reach FRONTEND_URL
  def self.webhook_url(webhook_id)
    base = setting('WEBHOOK_BASE_URL').presence || ENV.fetch('FRONTEND_URL')
    "#{base.chomp('/')}/webhooks/telegram_calls/#{webhook_id}"
  end

  def initialize(address: self.class.setting('GATEWAY_URL'), token: self.class.setting('GATEWAY_TOKEN'))
    @address = address.to_s.chomp('/')
    @token = token
  end

  # Raises when the gateway can't be used, for the super admin who sets it up
  def check!
    raise Error, I18n.t('errors.telegram_calls.https_needed') unless private_connection?

    capabilities = request(:get, 'capabilities')
    missing = NEEDED_CAPABILITIES.reject { |name| capabilities[name] }
    raise Error, I18n.t('errors.telegram_calls.missing_capabilities', names: missing.join(', ')) if missing.any?
  rescue Error => e
    raise unless e.http_status == UNAUTHORIZED

    raise Error.new(I18n.t('errors.telegram_calls.wrong_token'), http_status: e.http_status)
  end

  def account(account_id)
    request(:get, "accounts/#{account_id}")
  end

  def create_account(name:, phone_number:)
    # The gateway takes names of up to 100 bytes
    request(:post, 'accounts', body: { name: name.truncate_bytes(100), phone_number: phone_number, enabled: true })
  end

  def delete_account(account_id, revision:)
    request(:delete, "accounts/#{account_id}", revision: revision)
  end

  # Makes Telegram send a login code to the account
  def start_login(account_id)
    request(:post, "accounts/#{account_id}/auth/start", body: { request_id: SecureRandom.uuid })
  rescue Error => e
    raise unless e.http_status == TOO_MANY_REQUESTS

    raise Error.new(I18n.t('errors.telegram_calls.code_too_soon'), http_status: e.http_status)
  end

  # The last login attempt of the account, nil when there was none
  def login(account_id)
    request(:get, "accounts/#{account_id}/auth")
  rescue Error => e
    raise unless e.http_status == NOT_FOUND
  end

  # secret: { code: } or { password: }
  def submit_login(account_id, attempt_id, secret)
    request(:post, "accounts/#{account_id}/auth/#{secret.keys.first}", body: { attempt_id: attempt_id, **secret })
  end

  def log_out(account_id)
    request(:post, "accounts/#{account_id}/auth/logout")
  end

  def call(call_id)
    request(:get, "calls/#{call_id}")
  end

  # Calls a Telegram user for a person who talks from a browser. The caller chooses the call's id, a new UUID.
  def place_call(account_id, call_id:, telegram_user_id:, username:, record:)
    body = { id: call_id, telegram_user_id: telegram_user_id, username: username,
             browser_audio: true, record: record, recording_consent_confirmed: record }.compact
    request(:post, "accounts/#{account_id}/calls", body: body)
  rescue Error => e
    message = { NOT_FOUND => 'outgoing_unsupported', FORBIDDEN => 'outgoing_unsupported', TOO_MANY_REQUESTS => 'too_many_calls' }[e.http_status]
    raise if message.blank?

    raise Error.new(I18n.t("errors.telegram_calls.#{message}"), http_status: e.http_status)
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
    raise unless e.http_status == NOT_FOUND
  end

  private

  # The token, login codes and passwords cross this connection. Without HTTPS it must stay off the internet.
  def private_connection?
    uri = URI.parse(@address)
    return true if uri.is_a?(URI::HTTPS)

    addresses = Addrinfo.getaddrinfo(uri.hostname, nil, nil, :STREAM).map { |info| IPAddr.new(info.ip_address.split('%').first) }
    addresses.all? { |ip| ip.private? || ip.loopback? || VPN_ADDRESSES.include?(ip) }
  rescue SocketError => e
    raise unreachable(e)
  end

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
    headers = { 'Authorization' => "Bearer #{@token}", 'Content-Type' => 'application/json' }
    headers['If-Match'] = "\"#{revision}\"" if revision
    headers
  end

  def url(path)
    "#{@address}/api/v1/#{path}"
  end

  def unreachable(error)
    Rails.logger.warn("[TELEGRAM CALL] the voice gateway can't be reached: #{error.class}")
    Error.new(I18n.t('errors.telegram_calls.gateway_unreachable'))
  end
end
