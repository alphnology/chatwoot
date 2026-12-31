# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): marks a message to a Telegram Calls inbox as not
# sent, whoever wrote it (an automation, a macro or the API: the reply box offers private notes only).
class Calling::Telegram::UnsupportedMessageService < Base::SendOnChannelService
  private

  def channel_class
    Channel::TelegramAccount
  end

  def perform_reply
    Messages::StatusUpdateService.new(message, 'failed', I18n.t('errors.telegram_calls.messages_unsupported')).perform
  end
end
