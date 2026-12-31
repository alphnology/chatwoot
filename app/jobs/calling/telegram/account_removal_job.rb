# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): logs an account out of Telegram and removes it
# from the voice gateway, once its inbox is gone. The account must be named by its id: the connection is deleted.
class Calling::Telegram::AccountRemovalJob < ApplicationJob
  class NotReady < StandardError; end

  queue_as :low

  retry_on Calling::ProviderError, wait: :polynomially_longer, attempts: 10
  retry_on NotReady, wait: 5.seconds, attempts: 24

  # States of a gateway account that change by themselves in a moment, maybe to a logged-in one
  PASSING_STATES = %w[AUTHENTICATING RECONNECTING DRAINING].freeze

  def perform(gateway_account_id)
    gateway = Calling::Telegram::Gateway.new
    account = gateway.account(gateway_account_id)
    gateway.log_out(gateway_account_id) if account['state'] == 'CONNECTED'
    # Removing it before the logout is done would leave the gateway in the account's list of devices
    raise NotReady if account['state'] == 'CONNECTED' || PASSING_STATES.include?(account['state'])

    gateway.delete_account(gateway_account_id, revision: account['revision'])
  rescue Calling::Telegram::Gateway::Error => e
    raise unless e.http_status == Calling::Telegram::Gateway::NOT_FOUND
  end
end
