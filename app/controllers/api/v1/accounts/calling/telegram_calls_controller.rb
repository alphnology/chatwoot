# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the Telegram call actions the dashboard sends
# (dashboard/api/channel/telegram/telegramCallsAPI.js). They answer like the WhatsApp ones.
class Api::V1::Accounts::Calling::TelegramCallsController < Api::V1::Accounts::Calling::WhatsappCallsController
  # Calls the contact of a conversation, or of contact_id in inbox_id
  def initiate
    return render_unprocessable(I18n.t('errors.whatsapp.calls.sdp_offer_required')) if params[:sdp_offer].blank?

    inbox = initiate_inbox
    return render_unprocessable(I18n.t('errors.telegram_calls.unsupported_inbox')) unless can_call_from?(inbox)

    service = ::Calling::Telegram::OutboundCallService.new(conversation: initiate_conversation(inbox), user: Current.user,
                                                           sdp_offer: params[:sdp_offer])
    call = service.perform
    # Telegram can refuse a call before the browser even knows its id
    return render_unprocessable(ended_message(call)) unless call.active?

    render json: { id: call.id, call_id: call.provider_call_id, status: call.status,
                   conversation_id: call.conversation.display_id, sdp_answer: service.sdp_answer }
  end

  # The browser's WebRTC offer comes in and the gateway's answer goes back
  def accept
    @sdp_answer = call_service.accept(params.require(:sdp_offer))
    render json: { id: @call.id, status: @call.status, sdp_answer: @sdp_answer }
  end

  private

  def calls
    ::Calling::Call.telegram
  end

  def can_call_from?(inbox)
    inbox.telegram_calling_connection.present? && ::Calling::TelegramConnection.available_to?(Current.account)
  end

  def initiate_conversation(inbox)
    return @target_conversation if @target_conversation.present?

    contact = Current.account.contacts.find(params.require(:contact_id))
    ::Calling::Telegram::CallConversationService.new(contact: contact, inbox: inbox, user: Current.user).perform
  end

  def ended_message(call)
    I18n.t("errors.telegram_calls.#{call.end_reason}", default: :'errors.whatsapp.calls.already_ended')
  end

  def call_service
    ::Calling::Telegram::AgentCallService.new(call: @call, user: Current.user)
  end
end
