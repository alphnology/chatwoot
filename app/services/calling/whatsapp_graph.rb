# [ALPHNOLOGY] Octopus's own WhatsApp Cloud API calling client (Community Edition), written from
# Meta's Calling API reference. Every request goes to the inbox's Graph host
# (Channel::Whatsapp#graph_api_base_url), so emulator-flagged inboxes reach Palomar.
class Calling::WhatsappGraph
  DEFAULT_API_VERSION = 'v22.0'.freeze

  # Calling API error codes we act on, from Meta's calling troubleshooting guide
  KNOWN_ERROR_CODES = {
    100 => :invalid_parameter,
    138_000 => :calling_not_enabled,
    138_001 => :receiver_uncallable,
    138_003 => :duplicate_call,
    138_006 => :no_call_permission,
    138_009 => :permission_request_limit,
    138_012 => :business_initiated_call_limit,
    138_017 => :permanent_permission_exists
  }.freeze

  class Error < Calling::ProviderError
    attr_reader :code, :http_status, :details

    def initialize(message, code: nil, http_status: nil, details: nil)
      super(message)
      @code = code
      @http_status = http_status
      @details = details
    end

    def reason
      KNOWN_ERROR_CODES[code]
    end
  end

  def initialize(whatsapp_channel)
    @whatsapp_channel = whatsapp_channel
  end

  # Returns the `calling` object of the phone number settings
  def calling_settings
    response = HTTParty.get("#{phone_number_path}/settings", headers: headers)
    parse(response).fetch('calling', {})
  end

  def update_calling_settings(calling)
    response = HTTParty.post("#{phone_number_path}/settings", headers: headers, body: { calling: calling }.to_json)
    parse(response)
  end

  def pre_accept(call_id, sdp)
    call_action(call_id, 'pre_accept', session: { sdp_type: 'answer', sdp: sdp })
  end

  def accept(call_id, sdp, callback_data: nil)
    call_action(call_id, 'accept', session: { sdp_type: 'answer', sdp: sdp }, biz_opaque_callback_data: callback_data)
  end

  def reject(call_id)
    call_action(call_id, 'reject')
  end

  def terminate(call_id)
    call_action(call_id, 'terminate')
  end

  # Starts a business-initiated call and returns Meta's call id
  def connect(to:, sdp:, callback_data: nil)
    body = {
      messaging_product: 'whatsapp',
      **recipient_params(to),
      action: 'connect',
      session: { sdp_type: 'offer', sdp: sdp },
      biz_opaque_callback_data: callback_data
    }.compact
    response = HTTParty.post("#{phone_number_path}/calls", headers: headers, body: body.to_json)
    parse(response).dig('calls', 0, 'id')
  end

  def call_permissions(user_wa_id)
    query = user_wa_id.to_s.match?(RegexHelper::WHATSAPP_BSUID_REGEX) ? { recipient: user_wa_id } : { user_wa_id: user_wa_id }
    response = HTTParty.get("#{phone_number_path}/call_permissions", headers: headers, query: query)
    parse(response)
  end

  # Sends the interactive call permission request message and returns its message id
  def send_call_permission_request(to:, body_text: nil)
    interactive = { type: 'call_permission_request', action: { name: 'call_permission_request' } }
    interactive[:body] = { text: body_text } if body_text.present?
    body = { messaging_product: 'whatsapp', recipient_type: 'individual', **recipient_params(to), type: 'interactive', interactive: interactive }
    response = HTTParty.post("#{phone_number_path}/messages", headers: headers, body: body.to_json)
    parse(response).dig('messages', 0, 'id')
  end

  # The apps subscribed to the inbox's WhatsApp Business Account (solution-providers/manage-webhooks.md)
  def subscribed_apps
    response = HTTParty.get("#{node_path(whatsapp_channel.provider_config['business_account_id'])}/subscribed_apps", headers: headers)
    Array(parse(response)['data'])
  end

  # The webhook objects and fields an app subscribes to (Graph API app subscriptions edge); needs the app's token
  def app_subscriptions(app_id, app_secret)
    response = HTTParty.get("#{node_path(app_id)}/subscriptions", query: { access_token: "#{app_id}|#{app_secret}" })
    Array(parse(response)['data'])
  end

  private

  attr_reader :whatsapp_channel

  def call_action(call_id, action, extra = {})
    body = { messaging_product: 'whatsapp', call_id: call_id, action: action, **extra }.compact
    response = HTTParty.post("#{phone_number_path}/calls", headers: headers, body: body.to_json)
    parse(response)
  end

  # A BSUID goes in `recipient`; a phone number in `to`
  def recipient_params(identifier)
    if identifier.to_s.match?(RegexHelper::WHATSAPP_BSUID_REGEX)
      { recipient: identifier }
    else
      { to: identifier }
    end
  end

  def parse(response)
    raise build_error(response) unless response.success?

    body = response.parsed_response
    body.is_a?(Hash) ? body : {}
  end

  def build_error(response)
    body = response.parsed_response
    error = body.is_a?(Hash) && body['error'].is_a?(Hash) ? body['error'] : {}
    Error.new(
      error['message'].presence || "WhatsApp Graph API request failed with HTTP #{response.code}",
      code: error['code'],
      http_status: response.code,
      details: error.dig('error_data', 'details')
    )
  end

  def phone_number_path
    node_path(whatsapp_channel.provider_config['phone_number_id'])
  end

  def node_path(node_id)
    api_version = GlobalConfigService.load('WHATSAPP_API_VERSION', DEFAULT_API_VERSION)
    "#{whatsapp_channel.graph_api_base_url}/#{api_version}/#{node_id}"
  end

  def headers
    { 'Authorization' => "Bearer #{whatsapp_channel.provider_config['api_key']}", 'Content-Type' => 'application/json' }
  end
end
