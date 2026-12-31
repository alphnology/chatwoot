# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): handles the `connect` event of a
# user-initiated WhatsApp call (user-initiated-calls.md, Call Connect webhook). Records the call and its
# voice_call message in the caller's conversation and rings the agents who can take it; a call the
# inbox can't take is rejected at Meta and recorded as missed.
class Calling::WhatsappConnectService
  pattr_initialize [:inbox!, :value!, :call_payload!]

  def perform
    # Meta can deliver the same webhook more than once
    return if Calling::Call.whatsapp.exists?(provider_call_id: call_payload[:id])

    conversation = Calling::WhatsappCallContactService.new(inbox: inbox, value: value, call_payload: call_payload).perform
    return Rails.logger.info("[WHATSAPP CALL] no conversation for call #{call_payload[:id]}") if conversation.blank?

    return record_call(conversation, status: 'no-answer', end_reason: 'not_answered') if ended_before_connect?
    return refuse(conversation, status: 'rejected', end_reason: 'inbound_calls_disabled') unless accepts_inbound_calls?

    ring_user_ids = ring_recipient_ids
    return refuse(conversation, status: 'no-answer', end_reason: 'no_agents_available') if ring_user_ids.empty?

    call = record_call(conversation, status: 'ringing', ring_user_ids: ring_user_ids)
    Calling::CallBroadcaster.new(call).incoming(ring_user_ids)
  end

  private

  def channel
    inbox.channel
  end

  def account
    inbox.account
  end

  def ended_before_connect?
    Calling::WhatsappTerminateService.ended_before_connect?(inbox, call_payload[:id])
  end

  def accepts_inbound_calls?
    channel.voice_enabled? && channel.inbound_calls_enabled?
  end

  # Agents of the inbox (members and administrators) who are online and take calls
  def ring_recipient_ids
    candidate_ids = inbox.members.pluck(:id) | account.administrators.pluck(:id)
    account.account_users.where(user_id: candidate_ids & online_user_ids, accepts_calls: true).pluck(:user_id)
  end

  def online_user_ids
    OnlineStatusTracker.get_available_users(account.id).filter_map { |user_id, status| user_id.to_i if status == 'online' }
  end

  # Rejected at Meta first, so the caller isn't left ringing; recorded even when Meta refuses the reject
  def refuse(conversation, status:, end_reason:)
    begin
      Calling::WhatsappGraph.new(channel).reject(call_payload[:id])
    rescue Calling::WhatsappGraph::Error => e
      Rails.logger.warn("[WHATSAPP CALL] reject of #{call_payload[:id]} failed: #{e.message}")
    end
    record_call(conversation, status: status, end_reason: end_reason)
  end

  def record_call(conversation, status:, end_reason: nil, ring_user_ids: [])
    ActiveRecord::Base.transaction do
      message = create_message(conversation, status, end_reason, ring_user_ids)
      Calling::Call.create!(
        account: account, inbox: inbox, conversation: conversation, contact: conversation.contact, message: message,
        provider: :whatsapp, direction: :incoming, provider_call_id: call_payload[:id],
        status: status, end_reason: end_reason, meta: call_meta
      )
    end
  end

  # content_attributes.data is what dashboard/helper/voice.js reads to decide who rings
  def create_message(conversation, status, end_reason, ring_user_ids)
    conversation.messages.create!(
      account: account,
      inbox: inbox,
      message_type: :incoming,
      content_type: :voice_call,
      sender: conversation.contact,
      content: I18n.t('conversations.messages.voice_call.whatsapp'),
      content_attributes: {
        data: {
          call_id: call_payload[:id], provider: 'whatsapp', direction: 'inbound', status: status, end_reason: end_reason,
          ring_user_ids: ring_user_ids, dismissed_user_ids: []
        }
      }
    )
  end

  def call_meta
    {
      'sdp_offer' => call_payload.dig(:session, :sdp),
      'deeplink_payload' => call_payload[:deeplink_payload],
      'cta_payload' => call_payload[:cta_payload],
      'recording_enabled' => channel.recording_enabled?
    }.compact
  end
end
