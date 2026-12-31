# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): an agent calls a Telegram contact through the
# voice gateway. The call's id is chosen here and recorded first, so events that outrun the gateway's answer find it.
class Calling::Telegram::OutboundCallService < Calling::WhatsappOutboundCallService
  # The WebRTC answer for the agent's browser, once the call is placed
  attr_reader :sdp_answer

  def perform
    raise Calling::WhatsappCallConversationService::ContactUnreachable, I18n.t('errors.telegram_calls.unknown_contact') if telegram_id.blank?

    call = create_call
    begin
      place(call)
    rescue Calling::ProviderError
      hang_up(call)
      call.destroy!
      raise
    end
    record_connected(call)
    take_conversation
    call
  end

  private

  def create_call
    Calling::Call.create!(
      account: account, inbox: inbox, conversation: conversation, contact: conversation.contact,
      provider: :telegram, direction: :outgoing, provider_call_id: SecureRandom.uuid,
      status: 'ringing', accepted_by_agent: user, meta: { 'gateway_recording' => connection.recording_enabled? }
    )
  end

  def place(call)
    gateway.place_call(connection.gateway_account_id, call_id: call.provider_call_id, telegram_user_id: telegram_id.to_i,
                                                      username: username, record: call.recorded_by_gateway?)
    @sdp_answer = connect_browser(call)
  end

  # A call Telegram refuses at once is already over here, and only its record says why
  def connect_browser(call)
    gateway.connect_browser(call.provider_call_id, sdp_offer)
  rescue Calling::ProviderError
    reason = Calling::Telegram::EventService::REFUSALS[gateway.call(call.provider_call_id)['end_reason']]
    raise if reason.blank?

    raise Calling::Telegram::Gateway::Error, I18n.t("errors.telegram_calls.#{reason}")
  end

  # The gateway may have placed the call even when its answer was lost
  def hang_up(call)
    gateway.terminate(call.provider_call_id)
  rescue Calling::ProviderError => e
    Rails.logger.warn("[TELEGRAM CALL] hangup of #{call.provider_call_id} failed: #{e.message}")
  end

  # An event may already have changed the call. Its end was broadcast to no widget yet: repeat it for the new one.
  def record_connected(call)
    ActiveRecord::Base.transaction do
      call.lock!
      call.update!(message: create_message(call))
    end
    Calling::CallBroadcaster.new(call).ended unless call.active?
  end

  def message_provider
    'telegram'
  end

  # As with an answered call, an unassigned conversation goes to the agent who talks
  def take_conversation
    return if conversation.reload.assignee_id.present?

    Conversations::AssignmentService.new(conversation: conversation, assignee_id: user.id).perform
  end

  def telegram_id
    Calling::Telegram::CallConversationService.telegram_id(conversation.contact)
  end

  # Finds a person who only wrote to a bot, whom the account has never met
  def username
    attributes = conversation.contact.additional_attributes
    (attributes['username'].presence || attributes['social_telegram_user_name'])&.slice(/\A\w{1,32}\z/)
  end

  def connection
    inbox.telegram_calling_connection
  end

  def gateway
    connection.gateway
  end
end
