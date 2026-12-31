# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the conversation an agent's call to a Telegram
# contact belongs to: the one their next call or message would land in, or a new one for the agent.
class Calling::Telegram::CallConversationService < Calling::WhatsappCallConversationService
  pattr_initialize [:contact!, :inbox!, :user!]

  # The Telegram user a contact is, saved with their first call or message
  def self.telegram_id(contact)
    contact.identifier.to_s[/\Atelegram:(\d+)\z/, 1] || contact.additional_attributes['social_telegram_user_id'].presence&.to_s
  end

  private

  def find_or_create_contact_inbox
    contact_inbox = contact.contact_inboxes.where(inbox_id: inbox.id).order(:updated_at).last
    return contact_inbox if contact_inbox.present?
    raise ContactUnreachable, I18n.t('errors.telegram_calls.unknown_contact') if telegram_id.blank?

    # The inbox can know this Telegram user as another contact
    inbox.contact_inboxes.find_by(source_id: telegram_id) ||
      ContactInboxBuilder.new(contact: contact, inbox: inbox, source_id: telegram_id).perform
  end

  def new_conversation_attributes
    # With the agent as assignee, nobody else is given the conversation; chat_id lets them write through a bot
    { assignee_id: user.id, additional_attributes: inbox.telegram? ? { chat_id: telegram_id } : {} }
  end

  def telegram_id
    self.class.telegram_id(contact)
  end
end
