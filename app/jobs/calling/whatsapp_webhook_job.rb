# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): processes the `calls` webhook field of
# a WhatsApp Cloud inbox. Meta can send `connect` and `terminate` (or statuses) for the same call almost
# together, so the events of one call run one at a time under a lock per inbox and call id.
class Calling::WhatsappWebhookJob < MutexApplicationJob
  queue_as :high

  LOCK_KEY = 'CALLING_WHATSAPP_CALL_LOCK::%<inbox_id>s::%<call_id>s'.freeze
  LOCK_TIMEOUT = 15.seconds
  # Retry budget (20 × 1s) must exceed LOCK_TIMEOUT, so a waiting event outlives a stuck holder
  retry_on LockAcquisitionError, wait: 1.second, attempts: 20

  # value: the `value` of the webhook's `calls` change
  def perform(inbox, value)
    return unless inbox.channel.try(:voice_calling_supported?)

    Array(value[:calls]).each do |call_payload|
      with_lock(format(LOCK_KEY, inbox_id: inbox.id, call_id: call_payload[:id]), LOCK_TIMEOUT) do
        process_call_event(inbox, value, call_payload)
      end
    end
    # Call statuses (RINGING, ACCEPTED, REJECTED) only concern business-initiated calls
    Array(value[:statuses]).each do |status_payload|
      with_lock(format(LOCK_KEY, inbox_id: inbox.id, call_id: status_payload[:id]), LOCK_TIMEOUT) do
        Calling::WhatsappCallStatusService.new(inbox: inbox, status_payload: status_payload).perform
      end
    end
  end

  private

  def process_call_event(inbox, value, call_payload)
    service = case call_payload[:event]
              when 'connect'
                business_initiated?(call_payload) ? Calling::WhatsappOutboundConnectService : Calling::WhatsappConnectService
              when 'terminate'
                Calling::WhatsappTerminateService
              end
    return Rails.logger.debug { "[WHATSAPP CALL] ignored #{call_payload[:event]} for call #{call_payload[:id]}" } if service.blank?

    service.new(inbox: inbox, value: value, call_payload: call_payload).perform
  end

  def business_initiated?(call_payload)
    call_payload[:direction] == 'BUSINESS_INITIATED'
  end
end
