# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the `calling` block of a WhatsApp Cloud
# inbox's health (settings/inbox/components/WhatsappCallingHealth.vue). Each check reads Meta on its own and
# reports `unverified` when Meta can't be asked or doesn't answer, so a Graph failure never breaks the health page.
class Calling::WhatsappHealth
  # Meta's restriction types (call-settings.md, Response with calling restrictions) the dashboard explains
  RESTRICTION_TYPES = %w[RESTRICTED_BUSINESS_INITIATED_CALLING RESTRICTED_USER_INITIATED_CALLING].freeze
  WABA_WEBHOOK_OBJECT = 'whatsapp_business_account'.freeze

  def initialize(channel)
    @channel = channel
  end

  def perform
    settings = calling_settings
    {
      meta_status: meta_status(settings),
      webhook_subscription: webhook_subscription,
      eligibility: eligibility(settings)
    }
  end

  private

  attr_reader :channel

  def meta_status(settings)
    return unverified if settings.nil?

    { status: settings['status'] == 'ENABLED' ? 'enabled' : 'disabled' }
  end

  def eligibility(settings)
    return unverified.merge(restrictions: []) if settings.nil?

    restrictions = active_restrictions(settings)
    { status: restrictions.any? ? 'restricted' : 'eligible', restrictions: restrictions }
  end

  # A type Meta adds later (such as the call-button-hidden variant) is shown as the restriction it extends
  def active_restrictions(settings)
    Array(settings.dig('restrictions', 'restrictions_list')).filter_map do |restriction|
      type = RESTRICTION_TYPES.find { |known| restriction['type'].to_s.start_with?(known) }
      expires_at = Time.zone.at(restriction['expiration'].to_i)
      { type: type, expires_at: expires_at.iso8601 } if type.present? && expires_at.future?
    end
  end

  # The WABA must have the app subscribed, and the app must subscribe its WABA webhooks to the `calls` field
  def webhook_subscription
    apps = guarded { graph.subscribed_apps }
    return unverified if apps.nil?
    return { status: 'missing', reason: 'app_not_subscribed' } unless app_subscribed?(apps)

    app_id, app_secret = app_credentials(apps)
    return unverified if app_id.blank? || app_secret.blank?

    subscriptions = guarded { graph.app_subscriptions(app_id, app_secret) }
    return unverified if subscriptions.nil?

    calls_subscribed?(subscriptions) ? { status: 'configured' } : { status: 'missing', reason: 'calls_field_missing' }
  end

  def app_subscribed?(apps)
    return false if apps.empty?
    return true if installation_app_id.blank? || own_app_secret.present?

    subscribed_app_ids(apps).include?(installation_app_id)
  end

  # An inbox set up with its own Meta app keeps that app's secret, and its app is the one subscribed to its WABA.
  # Any other inbox uses the installation's Meta app, whatever its recorded source: inboxes created before
  # `source` was stored have none.
  def app_credentials(apps)
    return [installation_app_id, GlobalConfigService.load('WHATSAPP_APP_SECRET', '')] if own_app_secret.blank?

    app_ids = subscribed_app_ids(apps)
    [app_ids.one? ? app_ids.first : nil, own_app_secret]
  end

  def calls_subscribed?(subscriptions)
    waba_subscription = subscriptions.find { |subscription| subscription['object'] == WABA_WEBHOOK_OBJECT }
    fields = Array(waba_subscription&.dig('fields')).map { |field| field.is_a?(Hash) ? field['name'] : field }
    fields.include?('calls')
  end

  def subscribed_app_ids(apps)
    apps.filter_map { |app| app.dig('whatsapp_business_api_data', 'id')&.to_s }
  end

  def installation_app_id
    GlobalConfigService.load('WHATSAPP_APP_ID', '').to_s
  end

  def own_app_secret
    channel.provider_config['app_secret']
  end

  def calling_settings
    guarded { graph.calling_settings }
  end

  # Network errors included: any failure to ask Meta only makes the check unverified
  def guarded
    yield
  rescue StandardError => e
    Rails.logger.warn("[WHATSAPP CALL] calling health check failed for channel #{channel.id}: #{e.message}")
    nil
  end

  def unverified
    { status: 'unverified' }
  end

  def graph
    @graph ||= Calling::WhatsappGraph.new(channel)
  end
end
