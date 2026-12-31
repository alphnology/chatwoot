# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): connects an inbox to a Telegram account at the
# voice gateway, so calls to that account ring the inbox's agents. Its call settings are the ones a WhatsApp
# channel keeps in provider_config, so the same ringing code and Calls tab controls work for both.
#
# == Schema Information
#
# Table name: calling_telegram_connections
#
#  id                   :bigint           not null, primary key
#  api_token            :text             not null
#  gateway_account_name :string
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
#  index_calling_telegram_connections_on_webhook_id          (webhook_id) UNIQUE
#
class Calling::TelegramConnection < ApplicationRecord
  include Calling::WhatsappChannelSettings

  self.table_name = 'calling_telegram_connections'

  if Chatwoot.encryption_configured?
    encrypts :api_token
    encrypts :webhook_secret
  end

  belongs_to :account
  belongs_to :inbox

  validates :api_token, :webhook_id, :webhook_secret, presence: true
  validates :gateway_account_id, presence: true, uniqueness: true

  before_destroy :release

  # Calls work on inboxes whose contacts are Telegram users, or that take any contact
  def self.available_for?(inbox)
    Calling::Telegram::Gateway.configured? && (inbox.telegram? || inbox.api?)
  end

  def gateway
    Calling::Telegram::Gateway.new(api_token: api_token)
  end

  def voice_enabled?
    true
  end

  def inbound_calls_enabled?
    provider_config['inbound_calls_enabled'] != false
  end

  # Ends what this connection has at the gateway, before it is removed or replaced
  def release
    end_calls
    remove_webhook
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
end
