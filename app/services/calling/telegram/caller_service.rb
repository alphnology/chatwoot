# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the contact and conversation of a Telegram
# caller, found or created with the rules Telegram::IncomingMessageService uses for messages.
class Calling::Telegram::CallerService
  include ::Telegram::ContactIdentifier

  # gateway_call: the call as the gateway's API returns it
  pattr_initialize [:inbox!, :gateway_call!]

  def blocked?
    contact.blocked?
  end

  def conversation
    conversations = contact_inbox.conversations
    existing = inbox.lock_to_single_conversation ? conversations.last : conversations.where.not(status: :resolved).last
    existing || Conversation.create!(
      account_id: inbox.account_id, inbox_id: inbox.id, contact_id: contact.id, contact_inbox_id: contact_inbox.id, call_ringing: true,
      # Lets agents reply through the bot, once the caller has started it
      additional_attributes: inbox.telegram? ? { chat_id: telegram_id } : {}
    )
  end

  # Names a contact the call created before the gateway knew who was calling; nil when it already has a name
  def update_name
    return if caller_details.blank? || contact.name != unnamed

    contact.update!(name: caller_details['name'].presence || unnamed,
                    additional_attributes: contact.additional_attributes.merge(telegram_attributes.stringify_keys))
  end

  private

  delegate :contact, to: :contact_inbox

  def contact_inbox
    @contact_inbox ||= ContactInboxWithContactBuilder.new(
      source_id: telegram_id.to_s, inbox: inbox,
      contact_attributes: {
        name: caller_details&.dig('name').presence || unnamed,
        identifier: telegram_identifier(telegram_id),
        additional_attributes: telegram_attributes
      }
    ).perform.tap { |contact_inbox| identify_telegram_contact(contact_inbox.contact, telegram_id) }
  end

  def telegram_id
    gateway_call['peer_id']
  end

  def caller_details
    gateway_call['caller']
  end

  def unnamed
    "Telegram #{telegram_id}"
  end

  def telegram_attributes
    username = caller_details&.dig('username')
    { username: username, social_telegram_user_id: telegram_id, social_telegram_user_name: username }.compact
  end
end
