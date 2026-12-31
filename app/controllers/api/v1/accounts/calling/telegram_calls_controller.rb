# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the Telegram call actions the dashboard sends
# (dashboard/api/channel/telegram/telegramCallsAPI.js). They answer like the WhatsApp ones.
class Api::V1::Accounts::Calling::TelegramCallsController < Api::V1::Accounts::Calling::WhatsappCallsController
  # The browser's WebRTC offer comes in and the gateway's answer goes back
  def accept
    @sdp_answer = call_service.accept(params.require(:sdp_offer))
    render json: { id: @call.id, status: @call.status, sdp_answer: @sdp_answer }
  end

  private

  def calls
    ::Calling::Call.telegram
  end

  def call_service
    ::Calling::Telegram::AgentCallService.new(call: @call, user: Current.user)
  end
end
