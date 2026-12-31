# [ALPHNOLOGY] Creates a Telegram Calls inbox (settings/inbox/channels/TelegramCalls.vue). Its account still has
# to log in to Telegram: Api::V1::Accounts::Calling::TelegramLoginsController.
class Api::V1::Accounts::Channels::TelegramAccountChannelsController < Api::V1::Accounts::BaseController
  before_action :authorize_request
  before_action :ensure_available

  rescue_from ::Calling::ProviderError, with: :render_provider_error

  def create
    @inbox = unfinished_inbox
    @inbox ? @inbox.update!(name: params.require(:name)) : create_inbox
    render 'api/v1/accounts/inboxes/show'
  end

  private

  # A setup that was left before the login or the agents goes on with the inbox it already has
  def unfinished_inbox
    connection = ::Calling::TelegramConnection.find_by(account: Current.account, phone_number: params.require(:phone_number))
    inbox = connection&.inbox
    inbox if inbox&.telegram_account? && inbox.inbox_members.none?
  end

  def create_inbox
    ActiveRecord::Base.transaction do
      channel = Channel::TelegramAccount.create!(account: Current.account)
      @inbox = Current.account.inboxes.create!(name: params.require(:name), channel: channel)
      ::Calling::Telegram::ConnectionService.new(inbox: @inbox, phone_number: params.require(:phone_number)).perform
    end
  end

  def authorize_request
    authorize ::Inbox
  end

  def ensure_available
    return if ::Calling::TelegramConnection.available_to?(Current.account)

    render_could_not_create_error(I18n.t('errors.telegram_calls.not_available'))
  end

  def render_provider_error(error)
    render_could_not_create_error(error.message)
  end
end
