# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): handles the `connect` event of a
# user-initiated WhatsApp call (user-initiated-calls.md, Call Connect webhook). Records the call and its
# voice_call message in the caller's conversation and rings the agents who can take it
# (Calling::WhatsappRingService); a call the inbox can't take is rejected at Meta and recorded as missed,
# and a call from a blocked contact is rejected at Meta without a trace.
class Calling::WhatsappConnectService
  pattr_initialize [:inbox!, :value!, :call_payload!]

  def perform
    # Meta can deliver the same webhook more than once
    return if Calling::Call.whatsapp.exists?(provider_call_id: call_payload[:id])

    contact_service = Calling::WhatsappCallContactService.new(inbox: inbox, value: value, call_payload: call_payload)
    conversation = contact_service.perform
    return reject_at_meta if contact_service.blocked_caller?
    return Rails.logger.info("[WHATSAPP CALL] no conversation for call #{call_payload[:id]}") if conversation.blank?

    return missed(record_call(conversation, status: 'no-answer', end_reason: 'not_answered')) if ended_before_connect?
    return refuse(conversation, status: 'rejected', end_reason: 'inbound_calls_disabled') unless accepts_inbound_calls?

    ring(conversation)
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

  # Nobody online who takes calls and can open the conversation: missed straight away. Otherwise the call
  # rings, even when every candidate is busy: the caller then waits for the first agent who frees up.
  def ring(conversation)
    recipients = Calling::WhatsappRingRecipients.new(conversation: conversation)
    return refuse(conversation, status: 'no-answer', end_reason: 'no_agents_available') if recipients.candidate_ids.empty?

    assignee_id = first_ringing_assignee_id(conversation)
    plan = Calling::WhatsappRingPlan.new(channel: channel, available_ids: recipients.available_ids, rung_user_ids: [],
                                         phase: nil, assignee_id: assignee_id)
    ring_state = { 'phase' => plan.next_phase, 'assignee_id' => assignee_id }.compact
    call = record_call(conversation, status: 'ringing', ring_user_ids: plan.user_ids, ring_state: ring_state)
    Calling::WhatsappRingService.new(call: call).start(plan.user_ids)
  end

  # A returning caller's conversation already holds messages before this call
  def first_ringing_assignee_id(conversation)
    return unless channel.assignee_rings_first? && conversation.assignee_id.present?

    conversation.assignee_id if conversation.messages.exists?
  end

  # Rejected at Meta first, so the caller isn't left ringing; recorded even when Meta refuses the reject
  def refuse(conversation, status:, end_reason:)
    reject_at_meta
    missed(record_call(conversation, status: status, end_reason: end_reason))
  end

  def reject_at_meta
    Calling::WhatsappGraph.new(channel).reject(call_payload[:id])
  rescue Calling::WhatsappGraph::Error => e
    Rails.logger.warn("[WHATSAPP CALL] reject of #{call_payload[:id]} failed: #{e.message}")
  end

  # Follows a call that ended unanswered with the inbox's missed-call message
  def missed(call)
    Calling::WhatsappMissedCallReplyService.new(call: call).perform
  end

  def record_call(conversation, status:, end_reason: nil, ring_user_ids: [], ring_state: {})
    ActiveRecord::Base.transaction do
      message = create_message(conversation, status, end_reason, ring_user_ids)
      Calling::Call.create!(
        account: account, inbox: inbox, conversation: conversation, contact: conversation.contact, message: message,
        provider: :whatsapp, direction: :incoming, provider_call_id: call_payload[:id],
        status: status, end_reason: end_reason, meta: call_meta, ring_state: ring_state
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
