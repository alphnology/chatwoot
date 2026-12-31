# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): what an inbound call does in the caller's
# conversation, whoever carries it. Records the call and its voice_call message and rings the agents who can
# take it (Calling::WhatsappRingService). A call the inbox can't take is rejected at the provider and recorded
# as missed. Subclasses identify the caller and name the provider, its call id and the call's meta.
class Calling::InboundCallService
  private

  # Where the inbox keeps its call settings
  def channel
    inbox.call_settings
  end

  def account
    inbox.account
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

  # Rejected at the provider first, so the caller isn't left ringing; recorded even when it refuses the reject
  def refuse(conversation, status:, end_reason:)
    reject_at_provider
    missed(record_call(conversation, status: status, end_reason: end_reason))
  end

  # Follows a call that ended unanswered with the inbox's missed-call message
  def missed(call)
    Calling::WhatsappMissedCallReplyService.new(call: call).perform
  end

  def record_call(conversation, status:, end_reason: nil, ring_user_ids: [], ring_state: {})
    conversation.call_ringing = true # Until the call is answered or ends (Calling::Call#assign_conversation)
    ActiveRecord::Base.transaction do
      message = create_message(conversation, status, end_reason, ring_user_ids)
      Calling::Call.create!(
        account: account, inbox: inbox, conversation: conversation, contact: conversation.contact, message: message,
        provider: provider, direction: :incoming, provider_call_id: provider_call_id,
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
      content: I18n.t("conversations.messages.voice_call.#{provider}"),
      content_attributes: {
        data: {
          call_id: provider_call_id, provider: provider.to_s, direction: 'inbound', status: status, end_reason: end_reason,
          ring_user_ids: ring_user_ids, dismissed_user_ids: []
        }
      }
    )
  end
end
