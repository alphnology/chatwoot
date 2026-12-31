# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): which agents an inbound WhatsApp call rings
# next, by the inbox's routing settings (settingsPage/calls/CallWhoRings.vue). A returning caller's assignee
# rings alone first when they are available; then `simultaneous` rings every available agent and `sequential`
# adds the longest-idle available agent each step. Agents already rung are never rung again.
class Calling::WhatsappRingPlan
  # The assignee rings alone for the first step
  ASSIGNEE_PHASE = 'assignee'.freeze
  # The inbox's ring strategy decides who rings
  STRATEGY_PHASE = 'strategy'.freeze

  # available_ids: Calling::WhatsappRingRecipients#available_ids, longest idle first
  # phase: the phase the call is in, nil until it first rang someone
  # assignee_id: the returning caller's assignee, when the inbox rings them first
  pattr_initialize [:channel!, :available_ids!, :rung_user_ids!, :phase, :assignee_id]

  def user_ids
    plan.first
  end

  def next_phase
    plan.last
  end

  private

  def plan
    @plan ||= if assignee_first?
                [[assignee_id], ASSIGNEE_PHASE]
              elsif fresh_ids.empty?
                [[], phase]
              elsif channel.sequential_ringing?
                [[fresh_ids.first], STRATEGY_PHASE]
              else
                [fresh_ids, STRATEGY_PHASE]
              end
  end

  def assignee_first?
    phase.nil? && assignee_id.present? && fresh_ids.include?(assignee_id)
  end

  def fresh_ids
    available_ids - rung_user_ids
  end
end
