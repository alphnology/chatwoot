# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): connects an inbox to a Telegram account at the
# voice gateway and subscribes to that account's events. Connecting again replaces the token or the account and
# keeps the inbox's call settings.
class Calling::Telegram::ConnectionService
  # The token reaches several accounts, or not the one asked for
  class AccountRequired < StandardError
    attr_reader :accounts

    def initialize(accounts)
      super(I18n.t(accounts.empty? ? 'errors.telegram_calls.no_accounts' : 'errors.telegram_calls.choose_account'))
      @accounts = accounts.map { |account| account.slice('id', 'name') }
    end
  end

  pattr_initialize [:inbox!, :api_token!, :gateway_account_id]

  def perform
    # Read apart from the one changed below, to clean up with the token and webhook it had
    previous = Calling::TelegramConnection.find_by(inbox_id: inbox.id)
    connection = inbox.telegram_calling_connection || inbox.build_telegram_calling_connection(account: inbox.account)
    connection.assign_attributes(
      api_token: api_token, gateway_account_id: gateway_account['id'], gateway_account_name: gateway_account['name'],
      webhook_id: SecureRandom.uuid, webhook_secret: SecureRandom.hex(32)
    )
    connection.validate!
    subscribe(connection)
    previous&.release
    connection
  end

  private

  def gateway
    @gateway ||= Calling::Telegram::Gateway.new(api_token: api_token)
  end

  def gateway_account
    @gateway_account ||= begin
      accounts = gateway.accounts
      chosen = gateway_account_id.present? ? accounts.find { |account| account['id'] == gateway_account_id } : (accounts.first if accounts.one?)
      chosen || raise(AccountRequired, accounts)
    end
  end

  # Saved only once the gateway accepts the subscription, so a saved connection receives calls
  def subscribe(connection)
    connection.transaction do
      connection.save!
      gateway.create_webhook(webhook_id: connection.webhook_id, secret: connection.webhook_secret, gateway_account_id: connection.gateway_account_id)
    end
  end
end
