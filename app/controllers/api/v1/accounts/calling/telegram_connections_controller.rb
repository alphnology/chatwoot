# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): connects and disconnects an inbox's Telegram
# calls, from its Calls tab (settingsPage/TelegramCallingPage.vue).
class Api::V1::Accounts::Calling::TelegramConnectionsController < Api::V1::Accounts::Calling::BaseInboxController
  before_action :ensure_voice_feature_enabled, only: [:create]

  rescue_from ::Calling::Telegram::ConnectionService::AccountRequired, with: :render_accounts

  def create
    ::Calling::Telegram::ConnectionService.new(
      inbox: @inbox, api_token: params.require(:api_token), gateway_account_id: params[:gateway_account_id]
    ).perform
    render_inbox
  end

  def destroy
    @inbox.telegram_calling_connection&.destroy!
    @inbox.reload
    render_inbox
  end

  private

  def policy_action
    :update?
  end

  def ensure_calling_supported
    return if ::Calling::TelegramConnection.available_for?(@inbox)

    render_unprocessable(I18n.t('errors.telegram_calls.unsupported_inbox'))
  end

  # The accounts to choose from, when the token reaches several
  def render_accounts(error)
    render json: { message: error.message, accounts: error.accounts }, status: :unprocessable_entity
  end
end
