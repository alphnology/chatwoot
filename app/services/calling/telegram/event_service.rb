# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): applies one event of the voice gateway to the
# inbox's calls or login. Events carry no personal details and can arrive late, repeated or out of order, so a call
# or login is read from the gateway's API and a call only changed from a state the event applies to.
class Calling::Telegram::EventService
  # What a call becomes when the gateway reports its end
  FINAL_STATUSES = { 'in-progress' => 'completed', 'ringing' => 'no-answer' }.freeze
  END_REASONS = { 'completed' => 'contact_ended', 'no-answer' => 'not_answered', 'failed' => 'failed' }.freeze

  # event: the webhook body
  pattr_initialize [:connection!, :event!]

  def perform
    return connection.refresh_login if event['type'] == Calling::Telegram::Gateway::LOGIN_EVENT
    return receive_call if event['type'] == 'call.incoming'
    return if call.blank?

    case event['type']
    when 'call.caller' then name_caller
    when 'call.state' then finish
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

  def finish
    return unless Calling::Telegram::Gateway::ENDED_STATES.include?(data['state'])

    # An agent who declined or hung up already ended the call
    ended = call.with_lock { call.active? && call.update!(final_changes) }
    return unless ended

    call.sync_message!
    Calling::CallBroadcaster.new(call).ended
  end

  def final_changes
    status = data['state'] == 'FAILED' ? 'failed' : FINAL_STATUSES.fetch(call.status)
    duration = (Time.current - call.started_at).to_i if call.started_at.present?
    { status: status, end_reason: END_REASONS.fetch(status), duration_seconds: duration }
  end
end
