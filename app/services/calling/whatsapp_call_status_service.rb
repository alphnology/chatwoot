# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): a call status of a business-initiated
# WhatsApp call (business-initiated-calls.md, Call status webhook). RINGING: the contact's phone rings;
# ACCEPTED: the contact picked up; REJECTED: the contact declined, and a terminate follows. Each status only
# applies to a call still ringing, so repeated or late statuses change nothing.
class Calling::WhatsappCallStatusService
  pattr_initialize [:inbox!, :status_payload!]

  def perform
    call = Calling::Call.find_whatsapp_event_call(inbox, status_payload[:id], status_payload[:biz_opaque_callback_data])
    return Rails.logger.info("[WHATSAPP CALL] no call for status #{status_payload[:status]} of #{status_payload[:id]}") if call.blank?

    case status_payload[:status].to_s.upcase
    when 'RINGING'
      update(call) { |ringing| ringing.meta = (ringing.meta || {}).merge('contact_ringing_at' => event_time.to_i) }
    when 'ACCEPTED'
      accepted(call)
    when 'REJECTED'
      rejected(call)
    end
  end

  private

  def accepted(call)
    changed = update(call) do |ringing|
      ringing.status = 'in-progress'
      ringing.started_at = event_time
    end
    return unless changed

    call.sync_message!
    Calling::CallBroadcaster.new(call).outbound_accepted
  end

  def rejected(call)
    changed = update(call) do |ringing|
      ringing.status = 'rejected'
      ringing.end_reason = 'contact_rejected'
    end
    return unless changed

    call.sync_message!
    Calling::CallBroadcaster.new(call).ended
  end

  # Yields the call when it is still ringing and saves it; returns whether it did
  def update(call)
    call.with_lock do
      call.assign_provider_call_id(status_payload[:id])
      ringing = call.outgoing? && call.status == 'ringing'
      yield call if ringing
      call.save!
      ringing
    end
  end

  def event_time
    status_payload[:timestamp].present? ? Time.zone.at(status_payload[:timestamp].to_i) : Time.current
  end
end
