# [ALPHNOLOGY] A Telegram user's contact identifier. It lists them among the contacts, and makes a person who
# writes to a bot and calls (Calling::Telegram::CallerService) one contact.
module Telegram::ContactIdentifier
  private

  def telegram_identifier(telegram_id)
    "telegram:#{telegram_id}"
  end

  # For a contact saved before without one. Another contact of the same person can have it already.
  def identify_telegram_contact(contact, telegram_id)
    identifier = telegram_identifier(telegram_id)
    return if contact.identifier.present? || contact.account.contacts.exists?(identifier: identifier)

    contact.update(identifier: identifier) || contact.restore_attributes
  rescue ActiveRecord::RecordNotUnique
    contact.restore_attributes
  end
end
