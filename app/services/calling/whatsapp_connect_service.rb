# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): handles the `connect` event of a
# user-initiated WhatsApp call (user-initiated-calls.md, Call Connect webhook). Records the call and its
# voice_call message in the caller's conversation and rings the agents who can take it
# (Calling::WhatsappRingService); a call the inbox can't take is rejected at Meta and recorded as missed,
# and a call from a blocked contact is rejected at Meta without a trace.
class Calling::WhatsappConnectService < Calling::InboundCallService
  pattr_initialize [:inbox!, :value!, :call_payload!]

  def perform
    # Meta can deliver the same webhook more than once
    return if Calling::Call.whatsapp.exists?(provider_call_id: call_payload[:id])

    contact_service = Calling::WhatsappCallContactService.new(inbox: inbox, value: value, call_payload: call_payload)
    conversation = contact_service.perform
    return reject_at_provider if contact_service.blocked_caller?
    return Rails.logger.info("[WHATSAPP CALL] no conversation for call #{call_payload[:id]}") if conversation.blank?

    return missed(record_call(conversation, status: 'no-answer', end_reason: 'not_answered')) if ended_before_connect?
    return refuse(conversation, status: 'rejected', end_reason: 'inbound_calls_disabled') unless accepts_inbound_calls?

    ring(conversation)
  end

  private

  def provider
    :whatsapp
  end

  def provider_call_id
    call_payload[:id]
  end

  def ended_before_connect?
    Calling::WhatsappTerminateService.ended_before_connect?(inbox, call_payload[:id])
  end

  def accepts_inbound_calls?
    channel.voice_enabled? && channel.inbound_calls_enabled?
  end

  def reject_at_provider
    Calling::WhatsappGraph.new(channel).reject(call_payload[:id])
  rescue Calling::WhatsappGraph::Error => e
    Rails.logger.warn("[WHATSAPP CALL] reject of #{call_payload[:id]} failed: #{e.message}")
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
