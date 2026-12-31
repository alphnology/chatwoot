# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): what an agent does with a Telegram call.
# Only accepting differs from WhatsApp: here the browser makes the WebRTC offer and the gateway answers it.
class Calling::Telegram::AgentCallService < Calling::WhatsappAgentCallService
  # Returns the gateway's SDP answer
  def accept(sdp_offer)
    claim!
    begin
      provider_client.answer(call.provider_call_id, record: call.recorded_by_gateway?)
    rescue Calling::ProviderError
      release_claim
      raise
    end
    sdp_answer = connect_browser(sdp_offer)
    transition!(from: 'ringing', status: 'in-progress', started_at: Time.current)
    broadcaster.accepted
    sdp_answer
  end

  private

  # The caller is already through, so without the agent's audio the call can only end
  def connect_browser(sdp_offer)
    provider_client.connect_browser(call.provider_call_id, sdp_offer)
  rescue Calling::ProviderError
    transition!(from: 'ringing', status: 'failed', end_reason: 'failed')
    broadcaster.ended
    hang_up
    raise
  end

  def hang_up
    provider_client.terminate(call.provider_call_id)
  rescue Calling::ProviderError => e
    # The gateway hangs up by itself when no browser connects
    Rails.logger.warn("[TELEGRAM CALL] hangup of #{call.provider_call_id} failed: #{e.message}")
  end
end
