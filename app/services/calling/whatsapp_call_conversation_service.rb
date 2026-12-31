# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the conversation an agent's call to a
# contact from the contact panel belongs to. It reuses the contact's WhatsApp identity in the inbox and the
# conversation an incoming message would land in (Whatsapp::IncomingMessageBaseService#set_conversation),
# or starts one.
class Calling::WhatsappCallConversationService
  # The contact has no WhatsApp identity in the inbox and no phone number to create one from
  class ContactUnreachable < StandardError; end

  pattr_initialize [:contact!, :inbox!]

  def perform
    contact_inbox = find_or_create_contact_inbox
    conversations = contact_inbox.conversations
    conversation = inbox.lock_to_single_conversation ? conversations.last : conversations.where.not(status: :resolved).last
    conversation || Conversation.create!(account_id: inbox.account_id, inbox_id: inbox.id, contact_id: contact_inbox.contact_id,
                                         contact_inbox_id: contact_inbox.id, **new_conversation_attributes)
  end

  private

  def new_conversation_attributes
    {}
  end

  def find_or_create_contact_inbox
    contact_inbox = contact.contact_inboxes.where(inbox_id: inbox.id).order(:updated_at).last
    return contact_inbox if contact_inbox.present?
    raise ContactUnreachable, I18n.t('errors.whatsapp.calls.contact_phone_required') if contact.phone_number.blank?

    ContactInboxBuilder.new(contact: contact, inbox: inbox).perform
  end
end
