# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): what the inbox calling settings
# endpoints share. Only administrators reach them (InboxPolicy).
class Api::V1::Accounts::Calling::BaseInboxController < Api::V1::Accounts::BaseController
  before_action :fetch_inbox
  before_action :authorize_action
  before_action :ensure_calling_supported

  rescue_from ::Calling::ProviderError, with: :render_provider_error

  private

  def fetch_inbox
    @inbox = Current.account.inboxes.find(params[:id])
  end

  def authorize_action
    authorize @inbox, policy_action
  end

  def policy_action
    :"#{action_name}?"
  end

  def channel
    @inbox.call_settings
  end

  def ensure_calling_supported
    return if channel.is_a?(Channel::Whatsapp) && channel.voice_calling_supported?

    render_unprocessable(I18n.t('errors.whatsapp.calls.unsupported_inbox'))
  end

  def ensure_voice_feature_enabled
    return if Current.account.feature_enabled?(calls_feature)

    render_unprocessable(I18n.t('errors.whatsapp.calls.feature_disabled'))
  end

  # Telegram calls have a switch of their own
  def calls_feature
    @inbox.whatsapp? ? 'channel_voice' : ::Calling::TelegramConnection::FEATURE
  end

  # Saved without validation, like Channel::Whatsapp#enable_voice_calling!, to skip the remote credential re-check
  def save_provider_config(changes)
    channel.provider_config = channel.provider_config.merge(changes)
    channel.save!(validate: false)
  end

  def render_provider_error(error)
    render_unprocessable(error.message)
  end

  def render_inbox
    render 'api/v1/accounts/inboxes/show'
  end

  # The Calls tab reads `message`; the inbox health tab reads `error`
  def render_unprocessable(message)
    render json: { error: message, message: message }, status: :unprocessable_entity
  end
end
