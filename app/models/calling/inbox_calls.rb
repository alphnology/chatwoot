# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): an inbox's calls, whoever carries them.
module Calling::InboxCalls
  extend ActiveSupport::Concern

  included do
    # Telegram calls through the voice gateway
    has_one :telegram_calling_connection, dependent: :destroy, class_name: 'Calling::TelegramConnection'
  end

  def telegram_account?
    channel_type == 'Channel::TelegramAccount'
  end

  # What the calling backend reads the inbox's call settings from
  def call_settings
    whatsapp? ? channel : telegram_calling_connection
  end
end
