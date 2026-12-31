# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): processes one webhook event of the voice
# gateway. The events and ring steps of a call run one at a time, under the lock WhatsApp calls use.
class Calling::Telegram::EventJob < MutexApplicationJob
  queue_as :high

  retry_on LockAcquisitionError, wait: 1.second, attempts: 20
  # Telegram rings for under a minute, so a gateway that stays away longer has lost the call
  retry_on Calling::ProviderError, wait: 2.seconds, attempts: 5

  def perform(connection, event)
    service = Calling::Telegram::EventService.new(connection: connection, event: event)
    # A recording starts as the call is answered. It leaves the call as it is, so it must not hold up the answer.
    return service.perform if event['type'] == 'recording.state'

    lock_key = format(Calling::WhatsappWebhookJob::LOCK_KEY, inbox_id: connection.inbox_id, call_id: event.dig('data', 'call_id'))
    with_lock(lock_key, Calling::WhatsappWebhookJob::LOCK_TIMEOUT) { service.perform }
  end
end
