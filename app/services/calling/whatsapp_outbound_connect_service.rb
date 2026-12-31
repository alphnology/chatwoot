# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the `connect` event of a business-initiated
# WhatsApp call (business-initiated-calls.md, Call connect webhook). It carries the contact's SDP answer, which
# the agent who placed the call applies to their peer connection.
class Calling::WhatsappOutboundConnectService
  pattr_initialize [:inbox!, :value!, :call_payload!]

  def perform
    call = Calling::Call.find_whatsapp_event_call(inbox, call_payload[:id], call_payload[:biz_opaque_callback_data])
    return Rails.logger.info("[WHATSAPP CALL] no call for business-initiated connect #{call_payload[:id]}") if call.blank?

    # A call already ended (e.g. its terminate was processed first) has no peer connection left to answer
    Calling::CallBroadcaster.new(call).outbound_connected(sdp_answer) if store_answer(call) && call.active?
  end

  private

  def sdp_answer
    call_payload.dig(:session, :sdp)
  end

  # Returns whether this is the first answer: Meta can deliver the same webhook more than once
  def store_answer(call)
    call.with_lock do
      call.assign_provider_call_id(call_payload[:id])
      first_answer = call.meta&.dig('sdp_answer').blank?
      call.meta = (call.meta || {}).merge('sdp_answer' => sdp_answer) if first_answer
      call.save!
      first_answer
    end
  end
end
