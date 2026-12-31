# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): the WhatsApp call hours check and
# apply of the inbox Calls tab (WhatsappCallingPage.vue checkCallHours and applyInboxHours).
class Api::V1::Accounts::Calling::CallHoursController < Api::V1::Accounts::Calling::BaseInboxController
  before_action :ensure_voice_feature_enabled

  rescue_from ::Calling::CallHours::InvalidSchedule, with: :render_invalid_schedule

  def show
    call_hours = ::Calling::CallHours.new(@inbox)
    whatsapp_call_hours = call_hours.whatsapp_call_hours
    render json: { matches_whatsapp: call_hours.matches?(whatsapp_call_hours), call_hours: whatsapp_call_hours }
  end

  # Makes WhatsApp follow the inbox: its business hours when the inbox applies them to calls, otherwise none
  def update
    render json: { matches_whatsapp: true, call_hours: ::Calling::CallHours.new(@inbox).apply! }
  end

  private

  def policy_action
    :update?
  end

  def render_invalid_schedule(error)
    render_unprocessable(error.message)
  end
end
