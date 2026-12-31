# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): keeps an inbound WhatsApp call ringing the
# right agents while it rings. Each step (Calling::WhatsappRingStepJob) rings the agents the plan adds
# (Calling::WhatsappRingPlan) and schedules the next one: after ring_step_seconds while a sequential or
# assignee-first ring can still add someone, or after WAIT_RECHECK_SECONDS while nobody rings because every
# candidate is busy, so the first agent who frees up rings. A call whose rung agents all dismissed it, or that
# nobody can take any more, is rejected at Meta and recorded as missed.
#
# ring_state keeps `phase` (the plan's phase), `assignee_id` (the assignee who rings first, set at connect)
# and `step`, the number of the one step job that may still act: a newer schedule makes older jobs no-ops.
class Calling::WhatsappRingService
  WAIT_RECHECK_SECONDS = 5
  # Meta ends a call nobody accepts 30 to 60 seconds after its connect (user-initiated-calls.md);
  # no step is scheduled past this, even when its terminate webhook never arrives
  MAX_RING_DURATION = 90.seconds

  pattr_initialize [:call!]

  # Rings the agents the plan picked at connect (already on the call's message) and schedules the next step
  def start(user_ids)
    broadcaster.incoming(user_ids) if user_ids.any?
    schedule_next
  end

  # The scheduled step; only the latest scheduled one acts, and only while the call still rings unclaimed
  def advance(step)
    return unless call.ring_state['step'] == step && ringing_unclaimed?

    recipients = Calling::WhatsappRingRecipients.new(conversation: call.conversation)
    plan = build_plan(recipients)
    if plan.user_ids.any?
      ring(plan)
    elsif call.ringing_user_ids.empty?
      return end_unanswered('all_agents_dismissed') if call.rung_user_ids.any?
      return end_unanswered('no_agents_available') if recipients.candidate_ids.empty?
    end
    schedule_next
  end

  # Runs a step now, e.g. when the last agent ringing dismissed the call
  def advance_now
    Calling::WhatsappRingStepJob.perform_later(call.id, next_step!)
  end

  private

  def channel
    call.inbox.channel
  end

  def build_plan(recipients)
    Calling::WhatsappRingPlan.new(
      channel: channel, available_ids: recipients.available_ids, rung_user_ids: call.rung_user_ids,
      phase: call.ring_state['phase'], assignee_id: call.ring_state['assignee_id']
    )
  end

  def ringing_unclaimed?
    call.reload
    call.status == 'ringing' && call.accepted_by_agent_id.blank?
  end

  # Adds the agents to the ring on the call's message, locked against a concurrent dismiss
  def ring(plan)
    call.message.with_lock do
      call.sync_message!(ring_user_ids: call.ringing_user_ids | plan.user_ids)
    end
    call.update!(ring_state: call.ring_state.merge('phase' => plan.next_phase))
    broadcaster.incoming(plan.user_ids)
  end

  def schedule_next
    delay = next_step_delay
    return if delay.nil? || Time.current + delay > call.created_at + MAX_RING_DURATION

    Calling::WhatsappRingStepJob.set(wait: delay).perform_later(call.id, next_step!)
  end

  def next_step_delay
    return WAIT_RECHECK_SECONDS.seconds if call.ringing_user_ids.empty?
    return channel.ring_step_seconds.seconds if channel.sequential_ringing? || call.ring_state['phase'] == Calling::WhatsappRingPlan::ASSIGNEE_PHASE

    nil
  end

  def next_step!
    call.with_lock do
      step = call.ring_state['step'].to_i + 1
      call.update!(ring_state: call.ring_state.merge('step' => step))
      step
    end
  end

  # Recorded first, so no agent can claim the call any more, then rejected at Meta so the caller stops waiting
  def end_unanswered(end_reason)
    ended = call.with_lock do
      next false unless call.status == 'ringing' && call.accepted_by_agent_id.blank?

      call.update!(status: 'no-answer', end_reason: end_reason)
    end
    return unless ended

    reject_at_meta
    call.sync_message!
    broadcaster.ended
    Calling::WhatsappMissedCallReplyService.new(call: call).perform
  end

  def reject_at_meta
    Calling::WhatsappGraph.new(channel).reject(call.provider_call_id)
  rescue Calling::WhatsappGraph::Error => e
    Rails.logger.warn("[WHATSAPP CALL] reject of #{call.provider_call_id} failed: #{e.message}")
  end

  def broadcaster
    Calling::CallBroadcaster.new(call)
  end
end
