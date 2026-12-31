# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): one ring step of an inbound WhatsApp call
# (Calling::WhatsappRingService#advance). It runs under the call's webhook lock, so it never interleaves with
# the call's connect or terminate, and does nothing once the call stopped ringing or a newer step was scheduled.
class Calling::WhatsappRingStepJob < MutexApplicationJob
  queue_as :high

  retry_on LockAcquisitionError, wait: 1.second, attempts: 20

  def perform(call_id, step)
    call = Calling::Call.find_by(id: call_id)
    return if call.blank?

    lock_key = format(Calling::WhatsappWebhookJob::LOCK_KEY, inbox_id: call.inbox_id, call_id: call.provider_call_id)
    with_lock(lock_key, Calling::WhatsappWebhookJob::LOCK_TIMEOUT) do
      Calling::WhatsappRingService.new(call: call).advance(step)
    end
  end
end
