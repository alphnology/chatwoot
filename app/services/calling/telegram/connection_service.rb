# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): sets up a Telegram account at the voice gateway
# for an inbox, subscribes to its events and asks Telegram for a login code (Calling::Telegram::LoginService takes
# it from there). Connecting another number replaces the account and keeps the inbox's call settings.
class Calling::Telegram::ConnectionService
  pattr_initialize [:inbox!, :phone_number!]

  def perform
    return previous if previous.present? && previous.phone_number == connection.phone_number

    connection.validate!
    # An unfinished setup makes room at the gateway for the new one; a working account stays until it is replaced
    previous.destroy! if previous.present? && !previous.logged_in?
    set_up
    previous.release if previous&.logged_in?
    connection
  end

  private

  def previous
    return @previous if defined?(@previous)

    @previous = Calling::TelegramConnection.find_by(inbox_id: inbox.id)
  end

  def connection
    @connection ||= Calling::TelegramConnection.new(
      inbox: inbox, account: inbox.account, phone_number: phone_number, gateway_account_name: inbox.name,
      webhook_id: SecureRandom.uuid, webhook_secret: SecureRandom.hex(32), provider_config: previous&.provider_config || {}
    )
  end

  def gateway
    connection.gateway
  end

  # Saved only once the gateway accepts all of it, so what is saved can log in and receive calls
  def set_up
    gateway_account = gateway.create_account(name: inbox.name, phone_number: connection.phone_number)
    begin
      save_and_start(gateway_account['id'])
    rescue StandardError
      undo(gateway_account)
      raise
    end
  end

  def save_and_start(gateway_account_id)
    connection.transaction do
      previous&.delete
      connection.update!(gateway_account_id: gateway_account_id)
      gateway.create_webhook(webhook_id: connection.webhook_id, secret: connection.webhook_secret, gateway_account_id: gateway_account_id)
      gateway.start_login(gateway_account_id)
    end
  end

  def undo(gateway_account)
    gateway.delete_webhook(connection.webhook_id)
    gateway.delete_account(gateway_account['id'], revision: gateway_account['revision'])
  rescue Calling::ProviderError => e
    Rails.logger.warn("[TELEGRAM CALL] account #{gateway_account['id']} was left at the gateway: #{e.message}")
  end
end
