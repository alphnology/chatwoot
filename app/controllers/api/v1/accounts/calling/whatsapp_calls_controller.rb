# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): the inbound call actions the
# dashboard sends (dashboard/api/channel/whatsapp/whatsappCallsAPI.js).
class Api::V1::Accounts::Calling::WhatsappCallsController < Api::V1::Accounts::BaseController
  before_action :fetch_call

  rescue_from ::Calling::WhatsappGraph::Error, with: :render_graph_error
  rescue_from ::Calling::WhatsappAgentCallService::NotActionable, with: :render_conflict
  rescue_from CustomExceptions::CallAlreadyAccepted, with: :render_conflict

  def show
    render_call
  end

  def accept
    call_service.accept(params.require(:sdp_answer))
    render_call
  end

  def reject
    call_service.reject
    render_call
  end

  def dismiss
    call_service.dismiss
    render_call
  end

  def terminate
    call_service.terminate
    render_call
  end

  private

  def fetch_call
    @call = Calling::Call.whatsapp.where(account_id: Current.account.id).find(params[:id])
    authorize @call.conversation, :show?
  end

  def call_service
    ::Calling::WhatsappAgentCallService.new(call: @call, user: Current.user)
  end

  def render_call
    render 'api/v1/accounts/calling/whatsapp_calls/show'
  end

  def render_graph_error(error)
    render json: { error: error.message }, status: :unprocessable_entity
  end

  # 409 tells the dashboard the call is gone or someone else has it, so it drops the card
  def render_conflict(error)
    render json: { error: error.message }, status: :conflict
  end
end
