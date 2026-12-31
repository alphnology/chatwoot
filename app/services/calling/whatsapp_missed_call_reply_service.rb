# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the WhatsApp message an unanswered inbound
# call is followed by, when the inbox sends one ("If nobody answers", settingsPage/WhatsappCallingPage.vue).
# It is a template message in the call's conversation, so the usual send flow (SendReplyJob) delivers it.
# A user-initiated call opens WhatsApp's customer service window whether or not it is answered (calling/
# pricing.md), and its voice_call message is the incoming message Conversation#can_reply? sees; a message
# outside the window is skipped. Each call sends at most one.
class Calling::WhatsappMissedCallReplyService
  pattr_initialize [:call!]

  def perform
    return unless call.incoming? && call.status == 'no-answer'
    return unless channel.try(:missed_call_message_enabled?)
    return unless claim!
    return Rails.logger.info("[WHATSAPP CALL] missed-call message for #{call.provider_call_id} skipped: window closed") unless conversation.can_reply?

    conversation.messages.create!(
      account_id: conversation.account_id,
      inbox_id: conversation.inbox_id,
      message_type: :template,
      content: content,
      # Kept out of the greeting and out-of-office checks (Message.without_missed_call_messages)
      additional_attributes: { missed_call_message: true }
    )
  end

  private

  delegate :conversation, to: :call

  def channel
    call.inbox.channel
  end

  def content
    I18n.with_locale(call.account.locale) { channel.missed_call_message_text }
  end

  # Records the follow-up on the call, so a repeated end of the same call sends nothing
  def claim!
    call.with_lock do
      next false if call.meta&.dig('missed_call_message_at').present?

      call.update!(meta: (call.meta || {}).merge('missed_call_message_at' => Time.current.to_i))
    end
  end
end
