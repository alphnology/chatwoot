class Webhooks::TelegramEventsJob < MutexApplicationJob
  queue_as :default
  # [ALPHNOLOGY] The retries (19 x 2s) must outlast the 30s lock below, or a message could be dropped
  retry_on LockAcquisitionError, wait: 2.seconds, attempts: 20

  def perform(params = {})
    return unless params[:bot_token]

    channel = Channel::Telegram.find_by(bot_token: params[:bot_token])

    if channel_is_inactive?(channel)
      log_inactive_channel(channel, params)
      return
    end

    # [ALPHNOLOGY] One at a time per chat, so messages that arrive together share the conversation the first one creates
    chat_id = chat_id_of(params[:telegram])
    return process_event_params(channel, params) if chat_id.blank?

    with_lock(format(::Redis::Alfred::TELEGRAM_MESSAGE_MUTEX, inbox_id: channel.inbox.id, chat_id: chat_id), 30.seconds) do
      process_event_params(channel, params)
    end
  end

  private

  # An update holds one event, such as message, edited_message, business_message or callback_query
  def chat_id_of(update)
    return unless update.is_a?(Hash)

    event = update.values.grep(Hash).first || {}
    event.dig(:chat, :id) || event.dig(:message, :chat, :id)
  end

  def channel_is_inactive?(channel)
    return true if channel.blank?
    return true unless channel.account.active?

    false
  end

  def log_inactive_channel(channel, params)
    message = if channel&.id
                "Account #{channel.account.id} is not active for channel #{channel.id}"
              else
                "Channel not found for bot_token: #{params[:bot_token]}"
              end
    Rails.logger.warn("Telegram event discarded: #{message}")
  end

  def process_event_params(channel, params)
    return unless params[:telegram]

    if params.dig(:telegram, :edited_message).present? || params.dig(:telegram, :edited_business_message).present?
      Telegram::UpdateMessageService.new(inbox: channel.inbox, params: params['telegram'].with_indifferent_access).perform
    else
      Telegram::IncomingMessageService.new(inbox: channel.inbox, params: params['telegram'].with_indifferent_access).perform
    end
  end
end
