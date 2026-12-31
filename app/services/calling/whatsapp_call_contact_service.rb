# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): finds or creates the caller's contact,
# contact inbox and conversation for a WhatsApp `calls` webhook with the rules an incoming message
# uses (identity source ids, lock_to_single_conversation), by reading the call as if it were a message.
class Calling::WhatsappCallContactService < Whatsapp::IncomingMessageBaseService
  # value: the `value` of a `calls` webhook change; call_payload: one entry of its `calls`
  def initialize(inbox:, value:, call_payload:)
    super(inbox: inbox, params: value)
    @call_payload = call_payload
  end

  # Returns the conversation, or nil when the caller can't be identified or is blocked
  def perform
    processed_params
    set_contact
    return if @contact.blank? || blocked_caller?

    set_conversation
    @conversation
  end

  # A blocked contact's call is turned away without being recorded
  def blocked_caller?
    @contact.present? && @contact.blocked?
  end

  # The agent who answers gets the conversation (Calling::Call#assign_conversation)
  def conversation_params
    super.merge(call_ringing: true)
  end

  # The caller identifiers sit on the call where a message carries them
  def messages_data
    [@call_payload.slice(:from, :from_user_id, :from_parent_user_id)]
  end
end
