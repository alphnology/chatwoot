# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): connects an inbox to a Telegram account at the
# voice gateway, so calls to that account ring the inbox's agents. Its call settings are the ones a WhatsApp
# channel keeps in provider_config, so the same ringing code and Calls tab controls work for both.
#
# == Schema Information
#
# Table name: calling_telegram_connections
#
#  id                   :bigint           not null, primary key
#  gateway_account_name :string
#  logged_in            :boolean          default(FALSE), not null
#  phone_number         :string
#  provider_config      :jsonb            not null
#  webhook_secret       :text             not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  account_id           :bigint           not null
#  gateway_account_id   :string           not null
#  inbox_id             :bigint           not null
#  webhook_id           :string           not null
#
# Indexes
#
#  index_calling_telegram_connections_on_account_id          (account_id)
#  index_calling_telegram_connections_on_gateway_account_id  (gateway_account_id) UNIQUE
#  index_calling_telegram_connections_on_inbox_id            (inbox_id) UNIQUE
#  index_calling_telegram_connections_on_phone_number        (phone_number) UNIQUE
#  index_calling_telegram_connections_on_webhook_id          (webhook_id) UNIQUE
#
class Calling::TelegramConnection < ApplicationRecord
  include Calling::WhatsappChannelSettings

  FEATURE = 'telegram_calls'.freeze
  # The format the gateway takes
  PHONE_NUMBER_FORMAT = /\A\+[1-9]\d{6,14}\z/
  # What the gateway's account states say about its Telegram login; the others are passing
  LOGIN_STATES = { 'CONNECTED' => true, 'AWAITING_CODE' => false, 'AWAITING_PASSWORD' => false }.freeze

  self.table_name = 'calling_telegram_connections'

  encrypts :webhook_secret if Chatwoot.encryption_configured?

  belongs_to :account
  belongs_to :inbox

  normalizes :phone_number, with: ->(number) { number.gsub(/[\s().-]/, '') }

  # Blank on a connection to an account that was set up at the gateway itself
  validates :phone_number, format: { with: PHONE_NUMBER_FORMAT, message: ->(*) { I18n.t('errors.telegram_calls.invalid_number') } },
                           uniqueness: { message: ->(*) { I18n.t('errors.telegram_calls.number_in_use') } }, allow_nil: true
  validates :webhook_id, :webhook_secret, presence: true

  before_destroy :release
  after_update_commit :refresh_dashboards, if: :saved_change_to_logged_in?

  # Calls work on inboxes whose contacts are Telegram users, or that take any contact
  def self.available_for?(inbox)
    (inbox.telegram_account? || inbox.telegram? || inbox.api?) && available_to?(inbox.account)
  end

  def self.available_to?(account)
    account.feature_enabled?(FEATURE) && Calling::Telegram::Gateway.configured?
  end

  def gateway
    @gateway ||= Calling::Telegram::Gateway.new
  end

  def voice_enabled?
    true
  end

  # Turning the feature off for the account also stops its calls
  def inbound_calls_enabled?
    provider_config['inbound_calls_enabled'] != false && account.feature_enabled?(FEATURE)
  end

  # Reads from the gateway whether the account is still logged in to Telegram, and returns its state there
  def refresh_login
    state = gateway.account(gateway_account_id)['state']
    update!(logged_in: LOGIN_STATES.fetch(state, logged_in))
    state
  end

  # Ends what this connection has at the gateway, before it is removed or replaced
  def release
    end_calls
    remove_webhook
    remove_account if phone_number.present?
  end

  private

  # Nothing would report the end of these calls any more, and their agents would stay busy
  def end_calls
    Calling::Call.telegram.active.where(inbox_id: inbox_id).find_each do |call|
      call.update!(status: 'failed', end_reason: 'failed')
      call.sync_message!
      Calling::CallBroadcaster.new(call).ended
      gateway.terminate(call.provider_call_id)
    rescue Calling::ProviderError => e
      Rails.logger.warn("[TELEGRAM CALL] hangup of #{call.provider_call_id} failed: #{e.message}")
    end
  end

  # The gateway may be gone; the inbox can still be disconnected, and its events are then refused
  def remove_webhook
    gateway.delete_webhook(webhook_id)
  rescue Calling::ProviderError => e
    Rails.logger.warn("[TELEGRAM CALL] webhook of inbox #{inbox_id} was not removed: #{e.message}")
  end

  # Logging out takes a while; an account that never logged in goes at once, to free its place at the gateway
  def remove_account
    Calling::Telegram::AccountRemovalJob.public_send(logged_in? ? :perform_later : :perform_now, gateway_account_id)
  end

  # Open dashboards read the inbox again, which shows or clears its login warning
  def refresh_dashboards
    account.update_cache_key('inbox')
  end
end
