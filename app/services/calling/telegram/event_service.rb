# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): applies one event of the voice gateway to the
# inbox's calls or login. Events carry no personal details and can arrive late, repeated or out of order, so a call
# or login is read from the gateway's API and a call only changed from a state the event applies to.
class Calling::Telegram::EventService
  # What a call becomes when the gateway reports its end
  FINAL_STATUSES = { 'in-progress' => 'completed', 'ringing' => 'no-answer' }.freeze
  END_REASONS = { 'completed' => 'contact_ended', 'no-answer' => 'not_answered', 'failed' => 'failed' }.freeze
  # Why the gateway says a call to a contact was not possible, as our own end reasons
  REFUSALS = { 'UNKNOWN_USER' => 'contact_unknown', 'NOT_ALLOWED' => 'contact_not_allowed', 'RATE_LIMITED' => 'rate_limited' }.freeze
  UNANSWERED_REASONS = { 'BUSY' => 'contact_busy', **REFUSALS }.freeze
  COMPLETED_REASONS = { 'TIME_LIMIT' => 'time_limit', 'HANGUP' => 'agent_ended' }.freeze

  # event: the webhook body
  pattr_initialize [:connection!, :event!]

  def perform
    return connection.refresh_login if event['type'] == Calling::Telegram::Gateway::LOGIN_EVENT
    return receive_call if event['type'] == 'call.incoming'
    return if call.blank?

    case event['type']
    when 'call.caller' then name_caller
    when 'call.state' then change_state
    when 'recording.state' then fetch_recording
    end
  end

  private

  def data
    event['data']
  end

  def call
    @call ||= Calling::Call.telegram.find_by(inbox_id: connection.inbox_id, provider_call_id: data['call_id'])
  end

  def receive_call
    Calling::Telegram::IncomingCallService.new(connection: connection, gateway_call: gateway_call).perform
  end

  # The name usually follows a moment after the call: put it on the cards that are already ringing
  def name_caller
    renamed = Calling::Telegram::CallerService.new(inbox: connection.inbox, gateway_call: gateway_call).update_name
    return unless renamed && call.status == 'ringing' && call.accepted_by_agent_id.blank?

    Calling::CallBroadcaster.new(call).incoming(call.ringing_user_ids)
  end

  def gateway_call
    connection.gateway.call(data['call_id'])
  end

  def fetch_recording
    Calling::Telegram::RecordingJob.perform_later(call.id) if data['status'] == 'READY'
  end

  def change_state
    return finish if Calling::Telegram::Gateway::ENDED_STATES.include?(data['state'])

    contact_answered if data['state'] == 'ACTIVE' && call.outgoing?
  end

  def contact_answered
    answered = call.with_lock { call.status == 'ringing' && call.update!(status: 'in-progress', started_at: Time.current) }
    return unless answered

    call.sync_message!
    Calling::CallBroadcaster.new(call).outbound_accepted
  end

  def finish
    # An agent who declined or hung up already ended the call
    reason = gateway_end_reason if call.active?
    ended = call.with_lock { call.active? && call.update!(final_changes(reason)) }
    return unless ended

    call.sync_message!
    Calling::CallBroadcaster.new(call).ended
  end

  # Only adds detail, so the call ends without it
  def gateway_end_reason
    gateway_call['end_reason']
  rescue Calling::ProviderError
    nil
  end

  def final_changes(gateway_reason)
    status = data['state'] == 'FAILED' ? 'failed' : FINAL_STATUSES.fetch(call.status)
    duration = (Time.current - call.started_at).to_i if call.started_at.present?
    reasons = status == 'completed' ? COMPLETED_REASONS : UNANSWERED_REASONS
    { status: status, end_reason: reasons.fetch(gateway_reason, END_REASONS.fetch(status)), duration_seconds: duration }
  end
end
