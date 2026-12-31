# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): handles the `terminate` event of a
# WhatsApp `calls` webhook (user-initiated-calls.md and business-initiated-calls.md, Call Terminate webhook).
# Meta sends it however the call ended: either side hung up, an agent rejected or cancelled it, the contact
# declined it, or nobody answered before Meta's ring timeout.
class Calling::WhatsappTerminateService
  # A terminate processed before its connect: the connect then records a missed call instead of ringing
  ENDED_BEFORE_CONNECT_KEY = 'CALLING_WHATSAPP_CALL_ENDED_BEFORE_CONNECT::%<inbox_id>s::%<call_id>s'.freeze
  ENDED_BEFORE_CONNECT_TTL = 10.minutes

  def self.ended_before_connect?(inbox, call_id)
    Redis::Alfred.get(format(ENDED_BEFORE_CONNECT_KEY, inbox_id: inbox.id, call_id: call_id)).present?
  end

  pattr_initialize [:inbox!, :value!, :call_payload!]

  def perform
    # [ALPHNOLOGY] a business-initiated call is also found by its biz_opaque_callback_data
    call = Calling::Call.find_whatsapp_event_call(inbox, call_payload[:id], call_payload[:biz_opaque_callback_data])
    return mark_ended_before_connect if call.blank?

    was_active = nil
    # Locked against an agent action on the same call from the dashboard
    call.with_lock do
      call.assign_provider_call_id(call_payload[:id])
      was_active = call.active?
      apply_meta_timing(call)
      finish(call) if was_active
      call.meta = (call.meta || {}).merge('error' => meta_error) if meta_error.present?
      call.save!
    end
    call.sync_message!
    # A call the agent already rejected or ended was broadcast then; this only adds Meta's numbers
    announce_end(call) if was_active
  end

  private

  # An inbound call nobody answered is also followed by the inbox's missed-call message
  def announce_end(call)
    Calling::CallBroadcaster.new(call).ended
    Calling::WhatsappMissedCallReplyService.new(call: call).perform
  end

  def finish(call)
    call.status = final_status(call)
    call.end_reason ||= end_reason_for(call.status)
    call.duration_seconds ||= (Time.current - call.started_at).to_i if call.status == 'completed' && call.started_at.present?
  end

  # Meta reports COMPLETED even for unanswered calls; only answered calls carry a start_time
  def final_status(call)
    return 'failed' if meta_statuses.include?('FAILED')
    return 'completed' if call.status == 'in-progress' || call_payload[:start_time].present?

    'no-answer'
  end

  def end_reason_for(status)
    { 'failed' => 'failed', 'completed' => 'contact_ended', 'no-answer' => 'not_answered' }.fetch(status)
  end

  def apply_meta_timing(call)
    call.started_at = Time.zone.at(call_payload[:start_time].to_i) if call_payload[:start_time].present?
    call.duration_seconds = call_payload[:duration].to_i if call_payload[:duration].present?
  end

  # Meta documents `status` as COMPLETED or FAILED and shows it both as a string and as a list
  def meta_statuses
    Array.wrap(call_payload[:status]).map { |status| status.to_s.upcase }
  end

  def meta_error
    value[:errors]&.first&.slice(:code, :message)
  end

  def mark_ended_before_connect
    key = format(ENDED_BEFORE_CONNECT_KEY, inbox_id: inbox.id, call_id: call_payload[:id])
    Redis::Alfred.setex(key, '1', ENDED_BEFORE_CONNECT_TTL)
  end
end
