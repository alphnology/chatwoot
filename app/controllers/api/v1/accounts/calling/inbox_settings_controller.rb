# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): serves the inbox Calls tab
# actions the dashboard sends (dashboard/api/inboxes.js) for WhatsApp Cloud inboxes.
class Api::V1::Accounts::Calling::InboxSettingsController < Api::V1::Accounts::Calling::BaseInboxController
  # A setting the request sends with a value the Calls tab never offers
  class InvalidSetting < StandardError; end

  ROUTING_BOOLEAN_KEYS = %w[assignee_rings_first business_hours_calls_enabled].freeze
  ROUTING_SECONDS_RANGES = {
    'ring_step_seconds' => ::Calling::WhatsappChannelSettings::RING_STEP_SECONDS_RANGE,
    'call_cooldown_seconds' => ::Calling::WhatsappChannelSettings::CALL_COOLDOWN_SECONDS_RANGE
  }.freeze

  # Settings a Telegram connection keeps the way a WhatsApp channel does
  SHARED_ACTIONS = %w[set_inbound_calls set_call_recording call_routing].freeze

  before_action :ensure_voice_feature_enabled, except: [:disable_whatsapp_calling]

  rescue_from InvalidSetting, ::Calling::CallHours::InvalidSchedule, with: :render_invalid_setting

  def enable_whatsapp_calling
    channel.enable_voice_calling!
    render_inbox
  end

  def disable_whatsapp_calling
    channel.disable_voice_calling!
    render_inbox
  end

  def set_inbound_calls
    enabled = boolean_param(:inbound_calls_enabled)
    save_provider_config('inbound_calls_enabled' => enabled)
    render_inbox
  end

  def set_whatsapp_callback_permission
    enabled = boolean_param(:enabled)

    # Meta first, so a rejected change never shows as saved
    channel.provider_service.update_callback_permission_status(enabled ? 'ENABLED' : 'DISABLED')
    save_provider_config('callback_permission_enabled' => enabled)
    render_inbox
  end

  # Recording happens in the agent's browser (useWhatsappCallSession.js), which uploads it after the call
  def set_call_recording
    enabled = boolean_param(:recording_enabled)
    transcription = params.key?(:transcription_enabled) && boolean_param(:transcription_enabled)
    raise InvalidSetting, I18n.t('errors.whatsapp.calls.transcription_not_supported') if transcription

    save_provider_config('recording_enabled' => enabled)
    render_inbox
  end

  # Routing settings Calling::WhatsappRingService rings inbound calls by
  def call_routing
    changes = call_routing_changes
    hours_applied = channel.business_hours_calls_enabled?
    channel.provider_config = channel.provider_config.merge(changes)
    # Meta first, so hours it rejects never show as applied; Telegram calls are checked against them as they arrive
    apply_whatsapp_hours = @inbox.whatsapp? && channel.voice_enabled? && channel.business_hours_calls_enabled? != hours_applied
    ::Calling::CallHours.new(@inbox).apply! if apply_whatsapp_hours
    channel.save!(validate: false)
    render_inbox
  end

  private

  def ensure_calling_supported
    super unless @inbox.telegram_calling_connection.present? && SHARED_ACTIONS.include?(action_name)
  end

  def policy_action
    action_name == 'call_routing' ? :update? : super
  end

  # Only JSON booleans are documented
  def boolean_param(key)
    value = params[key]
    raise InvalidSetting, I18n.t('errors.whatsapp.calls.boolean_required', param: key) unless [true, false].include?(value)

    value
  end

  # The settings present in the request, each checked against the values the Calls tab offers
  def call_routing_changes
    changes = {}
    changes['ring_strategy'] = ring_strategy_param if params.key?(:ring_strategy)
    ROUTING_SECONDS_RANGES.each { |key, range| changes[key] = seconds_param(key, range) if params.key?(key) }
    ROUTING_BOOLEAN_KEYS.each { |key| changes[key] = boolean_param(key) if params.key?(key) }
    changes
  end

  def ring_strategy_param
    strategies = ::Calling::WhatsappChannelSettings::RING_STRATEGIES
    return params[:ring_strategy] if strategies.include?(params[:ring_strategy])

    raise InvalidSetting, I18n.t('errors.whatsapp.calls.invalid_ring_strategy', strategies: strategies.join(', '))
  end

  def seconds_param(key, range)
    value = params[key]
    return value if value.is_a?(Integer) && range.cover?(value)

    raise InvalidSetting, I18n.t('errors.whatsapp.calls.seconds_out_of_range', param: key, min: range.min, max: range.max)
  end

  def render_invalid_setting(error)
    render_unprocessable(error.message)
  end
end
