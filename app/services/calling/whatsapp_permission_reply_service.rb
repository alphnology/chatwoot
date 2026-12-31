# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): a WhatsApp call_permission_reply message
# (user-call-permissions.md, User call permission reply webhook). The contact's answer to a permission
# request, a permission from the business profile, the automatic callback permission of a call they placed,
# or Meta's automatic revocation after unanswered calls. It updates the permission the call button shows and
# is recorded as an activity message rather than as a contact message.
class Calling::WhatsappPermissionReplyService
  RESPONSES = %w[accept reject].freeze

  # message_payload: one entry of the `messages` of a WhatsApp Cloud webhook
  def self.handles?(message_payload)
    message_payload[:type] == 'interactive' &&
      message_payload.dig(:interactive, :type) == 'call_permission_reply' &&
      RESPONSES.include?(message_payload.dig(:interactive, :call_permission_reply, :response))
  end

  pattr_initialize [:conversation!, :message_payload!]

  # Returns the activity message, whose source id is the reply's message id. Meta's automatic replies are
  # recorded only when they change what the contact allows: every call the contact places renews the
  # callback permission, which is stored silently while an earlier one still holds.
  def perform
    notable = notable_change?
    accepted? ? grant : permissions.clear!
    return unless notable

    conversation.messages.create!(
      account_id: conversation.account_id,
      inbox_id: conversation.inbox_id,
      message_type: :activity,
      content: activity_content,
      source_id: message_payload[:id].to_s,
      content_attributes: { whatsapp_call_permission_reply: reply_attributes }
    )
  end

  private

  def reply
    message_payload.dig(:interactive, :call_permission_reply)
  end

  def accepted?
    reply[:response] == 'accept'
  end

  def permanent?
    reply[:is_permanent] == true
  end

  def automatic?
    reply[:response_source] == 'automatic'
  end

  def expires_at
    Time.zone.at(reply[:expiration_timestamp].to_i) if reply[:expiration_timestamp].present?
  end

  # A contact's own answer always is; an automatic one when calls become allowed, permanent or no longer allowed
  def notable_change?
    return true unless automatic?
    return permissions.active? unless accepted?

    !permissions.active? || (permanent? && !permissions.permanent?)
  end

  def grant
    permissions.grant!(permanent: permanent?, expires_at: expires_at)
  end

  def permissions
    Calling::WhatsappCallPermissions.new(contact: conversation.contact, inbox: conversation.inbox)
  end

  def activity_content
    I18n.t("conversations.activity.whatsapp_call.#{activity_key}", contact_name: conversation.contact.name, count: days_allowed)
  end

  def activity_key
    return automatic? ? 'permission_revoked_automatically' : 'permission_declined' unless accepted?
    return 'permission_granted_permanent' if permanent?
    return 'permission_granted' if expires_at.blank?

    automatic? ? 'permission_granted_by_call' : 'permission_granted_temporary'
  end

  def days_allowed
    return if expires_at.blank?

    [((expires_at - Time.current) / 1.day).ceil, 1].max
  end

  # context.id is the permission request message, or the call that gave an automatic callback permission
  def reply_attributes
    {
      response: reply[:response],
      is_permanent: permanent?,
      expires_at: (expires_at&.iso8601 unless permanent?),
      response_source: reply[:response_source],
      context_id: message_payload.dig(:context, :id)
    }.compact
  end
end
