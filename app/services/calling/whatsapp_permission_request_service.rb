# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): asks a WhatsApp contact for permission
# to call them with the free-form interactive call_permission_request message (user-call-permissions.md),
# which only goes out inside the 24-hour customer service window. The request is recorded as an outgoing
# message of the conversation; the contact's answer arrives as a call_permission_reply message.
class Calling::WhatsappPermissionRequestService
  REQUESTED = 'permission_requested'.freeze
  PENDING = 'permission_pending'.freeze

  # The contact can't be sent a free-form message now
  class WindowClosed < StandardError; end

  pattr_initialize [:conversation!, :user!]

  # Returns REQUESTED, or PENDING when Meta's request limit says one was sent recently
  def perform
    raise WindowClosed, I18n.t('errors.whatsapp.calls.permission_window_closed') unless conversation.can_reply?

    message_id = Calling::WhatsappGraph.new(inbox.channel).send_call_permission_request(
      to: conversation.contact_inbox.source_id, body_text: body_text
    )
    record_request(message_id)
    REQUESTED
  rescue Calling::WhatsappGraph::Error => e
    raise unless e.reason == :permission_request_limit

    PENDING
  end

  private

  delegate :inbox, to: :conversation

  def body_text
    inbox.channel.provider_config['call_permission_request_body'].presence ||
      I18n.t('conversations.messages.whatsapp.call_permission_request_body')
  end

  # The source id marks it as already sent, so SendReplyJob leaves it alone, and receives its delivery statuses
  def record_request(message_id)
    conversation.messages.create!(
      account: conversation.account,
      inbox: inbox,
      message_type: :outgoing,
      sender: user,
      content: body_text,
      source_id: message_id,
      content_attributes: { whatsapp_call_permission_request: true }
    )
  end
end
