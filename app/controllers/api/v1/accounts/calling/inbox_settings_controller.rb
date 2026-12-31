# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): serves the inbox Calls tab
# actions the dashboard sends (dashboard/api/inboxes.js) for WhatsApp Cloud inboxes.
class Api::V1::Accounts::Calling::InboxSettingsController < Api::V1::Accounts::BaseController
  before_action :fetch_inbox
  before_action :authorize_action
  before_action :ensure_calling_supported
  before_action :ensure_voice_feature_enabled, except: [:disable_whatsapp_calling]

  rescue_from ::Calling::WhatsappGraph::Error, with: :render_graph_error

  def enable_whatsapp_calling
    channel.enable_voice_calling!
    render 'api/v1/accounts/inboxes/show'
  end

  def disable_whatsapp_calling
    channel.disable_voice_calling!
    render 'api/v1/accounts/inboxes/show'
  end

  def set_inbound_calls
    enabled = boolean_param(:inbound_calls_enabled)
    return if performed?

    save_provider_config('inbound_calls_enabled' => enabled)
    render 'api/v1/accounts/inboxes/show'
  end

  def set_whatsapp_callback_permission
    enabled = boolean_param(:enabled)
    return if performed?

    # Meta first, so a rejected change never shows as saved
    channel.provider_service.update_callback_permission_status(enabled ? 'ENABLED' : 'DISABLED')
    save_provider_config('callback_permission_enabled' => enabled)
    render 'api/v1/accounts/inboxes/show'
  end

  private

  def fetch_inbox
    @inbox = Current.account.inboxes.find(params[:id])
  end

  def authorize_action
    authorize @inbox, :"#{action_name}?"
  end

  def channel
    @inbox.channel
  end

  def ensure_calling_supported
    return if channel.is_a?(Channel::Whatsapp) && channel.voice_calling_supported?

    render_unprocessable(I18n.t('errors.whatsapp.calls.unsupported_inbox'))
  end

  def ensure_voice_feature_enabled
    return if Current.account.feature_enabled?('channel_voice')

    render_unprocessable(I18n.t('errors.whatsapp.calls.feature_disabled'))
  end

  # Only JSON booleans are documented; anything else is a 422
  def boolean_param(key)
    value = params[key]
    return value if [true, false].include?(value)

    render_unprocessable(I18n.t('errors.whatsapp.calls.boolean_required', param: key))
  end

  # Saved without validation, like Channel::Whatsapp#enable_voice_calling!, to skip the remote credential re-check
  def save_provider_config(changes)
    channel.provider_config = channel.provider_config.merge(changes)
    channel.save!(validate: false)
  end

  def render_graph_error(error)
    render_unprocessable(error.message)
  end

  # The Calls tab reads `message`; the inbox health tab reads `error`
  def render_unprocessable(message)
    render json: { error: message, message: message }, status: :unprocessable_entity
  end
end
