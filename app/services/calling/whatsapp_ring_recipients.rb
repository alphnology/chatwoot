# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the agents an inbound WhatsApp call can
# ring. Candidates are online, take calls (account_user.accepts_calls) and can open the call's conversation
# (ConversationPolicy#show?), so nobody gets a ring they can't act on. Of those, agents on a call or in
# wrap-up (the inbox's call_cooldown_seconds) are busy; the rest are available, longest idle first.
#
# Idle time is the time since the agent's last answered call ended (Calling::Call#ended_at). An agent with
# no answered call in CALL_HISTORY_WINDOW has been idle the longest; ties go to the lower user id.
class Calling::WhatsappRingRecipients
  # How far back calls are read for who is on a call, in wrap-up or idle
  CALL_HISTORY_WINDOW = 1.day
  # The dashboard pings presence every 20 seconds, the same length as the default online window, so an agent
  # with the dashboard open briefly looks offline between pings, and longer in a background tab the browser
  # throttles. Ringing accepts presence up to a minute old so a caller is not turned away for that.
  RING_PRESENCE_WINDOW = 60.seconds

  pattr_initialize [:conversation!]

  def candidate_ids
    @candidate_ids ||= candidate_account_users.select { |account_user| can_open_conversation?(account_user) }.map(&:user_id)
  end

  def available_ids
    @available_ids ||= (candidate_ids - busy_ids).sort_by { |user_id| [last_call_ended_at[user_id].to_i, user_id] }
  end

  private

  delegate :account, :inbox, to: :conversation

  def channel
    inbox.call_settings
  end

  # Inbox members, administrators and members of the conversation's team: who ConversationPolicy can let in
  def candidate_account_users
    possible_ids = inbox.members.pluck(:id) | account.administrators.pluck(:id) | team_member_ids
    account.account_users.includes(:user).where(user_id: possible_ids & online_user_ids, accepts_calls: true).to_a
  end

  def team_member_ids
    conversation.team.present? ? conversation.team.members.pluck(:id) : []
  end

  def online_user_ids
    window = [RING_PRESENCE_WINDOW, OnlineStatusTracker::PRESENCE_DURATION].max
    OnlineStatusTracker.get_available_users(account.id, within: window).filter_map { |user_id, status| user_id.to_i if status == 'online' }
  end

  def can_open_conversation?(account_user)
    user_context = { user: account_user.user, account: account, account_user: account_user }
    ConversationPolicy.new(user_context, conversation).show?
  end

  def busy_ids
    on_call_ids | wrap_up_ids
  end

  def on_call_ids
    recent_calls.select(&:active?).map(&:accepted_by_agent_id)
  end

  # Wrap-up follows an answered call until the cooldown passes or its conversation is resolved
  def wrap_up_ids
    cooldown = channel.call_cooldown_seconds
    return [] unless cooldown.positive?

    last_answered_calls.filter_map do |user_id, call|
      user_id if call.ended_at > cooldown.seconds.ago && !call.conversation.resolved?
    end
  end

  def last_call_ended_at
    @last_call_ended_at ||= last_answered_calls.transform_values(&:ended_at)
  end

  # The agent's answered call that ended last, by agent
  def last_answered_calls
    @last_answered_calls ||= recent_calls.select(&:ended_at).group_by(&:accepted_by_agent_id)
                                         .transform_values { |calls| calls.max_by(&:ended_at) }
  end

  # Calls of any inbox of the account the candidates took or placed recently
  def recent_calls
    @recent_calls ||= Calling::Call.where(account_id: account.id, accepted_by_agent_id: candidate_ids, created_at: CALL_HISTORY_WINDOW.ago..)
                                   .includes(:conversation).to_a
  end
end
