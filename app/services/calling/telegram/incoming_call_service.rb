# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): handles a call the voice gateway announced to
# an inbox. The caller's Telegram ID is the contact's source id, as in Telegram::IncomingMessageService, so in
# a Telegram bot inbox their calls join the conversation of their messages.
class Calling::Telegram::IncomingCallService < Calling::InboundCallService
  # gateway_call: the call as the gateway's API returns it
  pattr_initialize [:connection!, :gateway_call!]

  def perform
    # The gateway can deliver the same event more than once
    return if Calling::Call.telegram.exists?(provider_call_id: provider_call_id)

    caller = Calling::Telegram::CallerService.new(inbox: inbox, gateway_call: gateway_call)
    # Any other state: answered or declined somewhere else before this event was read
    case gateway_call['state']
    when 'MISSED'
      record_call(caller.conversation, status: 'no-answer', end_reason: 'not_answered') unless caller.blocked?
    when 'INCOMING', 'RINGING'
      caller.blocked? ? reject_at_provider : take(caller.conversation)
    end
  end

  private

  delegate :inbox, to: :connection

  def provider
    :telegram
  end

  def provider_call_id
    gateway_call['id']
  end

  def take(conversation)
    return refuse(conversation, status: 'rejected', end_reason: 'inbound_calls_disabled') unless channel.inbound_calls_enabled?
    return refuse(conversation, status: 'no-answer', end_reason: 'outside_working_hours') if outside_call_hours?

    ring(conversation)
  end

  def outside_call_hours?
    channel.business_hours_calls_enabled? && inbox.out_of_office?
  end

  def reject_at_provider
    connection.gateway.reject(provider_call_id)
  rescue Calling::ProviderError => e
    Rails.logger.warn("[TELEGRAM CALL] reject of #{provider_call_id} failed: #{e.message}")
  end

  # The gateway records, so the agent's browser never does (Calling::Call#recording_enabled?)
  def call_meta
    { 'gateway_recording' => channel.recording_enabled? }
  end
end
