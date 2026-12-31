# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): what an agent does with a WhatsApp
# call from the dashboard (dashboard/composables/useCallSession.js). State changes are
# made under a row lock and only from the state they expect, so concurrent agents and webhooks can't both win.
class Calling::WhatsappAgentCallService
  # The call is no longer in a state the action applies to
  class NotActionable < StandardError; end

  pattr_initialize [:call!, :user!]

  # Pre-accepts, then accepts, with the agent's SDP answer (user-initiated-calls.md, parts 2 and 3)
  def accept(sdp_answer)
    claim!
    begin
      provider_client.pre_accept(call.provider_call_id, sdp_answer)
      provider_client.accept(call.provider_call_id, sdp_answer)
    rescue Calling::ProviderError
      release_claim
      raise
    end
    transition!(from: 'ringing', status: 'in-progress', started_at: Time.current)
    broadcaster.accepted
  end

  # Declines the call for everyone; the declining agent is recorded so the bubble can name them
  def reject
    claim!
    begin
      provider_client.reject(call.provider_call_id)
    rescue Calling::ProviderError
      release_claim
      raise
    end
    transition!(from: 'ringing', status: 'rejected', end_reason: 'agent_rejected')
    broadcaster.ended
  end

  # Stops the ring for this agent only (all their tabs); the call keeps ringing the other agents. When nobody
  # is left ringing, the next ring step runs now: it rings the next agent or ends the call as missed.
  def dismiss
    return unless call.status == 'ringing'

    last_ringing = remove_from_ring
    Calling::WhatsappRingService.new(call: call).advance_now if last_ringing && call.incoming?
  end

  # Hangs up an answered call, or a call the agent placed that still rings (cancelled, so it ends unanswered);
  # Meta's terminate webhook later adds its own timing
  def terminate
    raise NotActionable, I18n.t('errors.whatsapp.calls.not_answered') if call.incoming? && call.status == 'ringing'
    return unless call.active?
    raise NotActionable, I18n.t('errors.voice.cannot_end_call') unless call.accepted_by_agent_id == user.id

    provider_client.terminate(call.provider_call_id)
    transition!(**end_changes)
    broadcaster.ended
  end

  private

  # Takes the agent off the call's ring; returns whether they were the last agent it still rang
  def remove_from_ring
    call.message.with_lock do
      ringing = call.ringing_user_ids
      dismissed = Array(call.message.content_attributes.dig('data', 'dismissed_user_ids'))
      call.sync_message!(ring_user_ids: ringing - [user.id], dismissed_user_ids: dismissed | [user.id])
      ringing == [user.id]
    end
  end

  def end_changes
    return { from: 'ringing', status: 'no-answer', end_reason: 'agent_cancelled' } if call.status == 'ringing'

    { from: 'in-progress', status: 'completed', end_reason: 'agent_ended', duration_seconds: (Time.current - call.started_at).to_i }
  end

  def claim!
    call.with_lock do
      raise NotActionable, I18n.t('errors.whatsapp.calls.already_ended') unless call.status == 'ringing'
      raise CustomExceptions::CallAlreadyAccepted, { agent_name: call.accepted_by_agent&.available_name } if call.accepted_by_agent_id.present?

      call.update!(accepted_by_agent: user)
    end
  end

  def release_claim
    call.with_lock do
      call.update!(accepted_by_agent: nil) if call.status == 'ringing' && call.accepted_by_agent_id == user.id
    end
  end

  # Applies the change only if the call is still where this action found it, e.g. not ended by a webhook meanwhile
  def transition!(from:, **changes)
    call.with_lock do
      raise NotActionable, I18n.t('errors.whatsapp.calls.already_ended') unless call.status == from

      call.update!(changes)
    end
    call.sync_message!
  end

  def provider_client
    @provider_client ||= call.provider_client
  end

  def broadcaster
    Calling::CallBroadcaster.new(call)
  end
end
