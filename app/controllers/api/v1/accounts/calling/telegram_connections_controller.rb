# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): connects an inbox to a Telegram account and
# disconnects it, from its Calls tab (settingsPage/TelegramCallingPage.vue).
class Api::V1::Accounts::Calling::TelegramConnectionsController < Api::V1::Accounts::Calling::BaseInboxController
  def create
    ::Calling::Telegram::ConnectionService.new(inbox: @inbox, phone_number: params.require(:phone_number)).perform
    @inbox.reload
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
end
