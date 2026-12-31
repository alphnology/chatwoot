# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the WhatsApp call permission a contact
# gave an inbox, kept in contact.additional_attributes['whatsapp_call_permissions'][inbox_id] as the
# conversation call button reads it (ConversationCallButton.vue): { permanent, expires_at }. It mirrors
# Meta's last answer for display; Meta stays the source of truth when a call is placed.
class Calling::WhatsappCallPermissions
  ATTRIBUTE = 'whatsapp_call_permissions'.freeze

  pattr_initialize [:contact!, :inbox!]

  # expires_at: when a temporary permission lapses; nil for a permanent one
  def grant!(permanent:, expires_at:)
    update! do |permissions|
      permissions[inbox.id.to_s] = { 'permanent' => permanent, 'expires_at' => (expires_at&.iso8601 unless permanent) }
    end
  end

  # Whether the stored permission still allows calls: permanent, without a known expiry, or not yet expired
  def active?
    permission = stored
    return false if permission.blank?
    return true if permission['permanent'] == true || permission['expires_at'].blank?

    Time.zone.parse(permission['expires_at']) > Time.current
  end

  def permanent?
    stored&.dig('permanent') == true
  end

  def clear!
    update! { |permissions| permissions.delete(inbox.id.to_s) }
  end

  private

  def stored
    (contact.additional_attributes || {}).dig(ATTRIBUTE, inbox.id.to_s)
  end

  def update!
    contact.with_lock do
      attributes = contact.additional_attributes || {}
      permissions = (attributes[ATTRIBUTE] || {}).dup
      before = permissions.dup
      yield permissions
      next if permissions == before

      contact.update!(additional_attributes: attributes.merge(ATTRIBUTE => permissions))
    end
  end
end
