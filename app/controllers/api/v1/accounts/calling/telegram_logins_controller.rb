# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the steps of logging an inbox's account in to
# Telegram (settings/inbox/components/TelegramLogin.vue). Each answers with the state of the login.
class Api::V1::Accounts::Calling::TelegramLoginsController < Api::V1::Accounts::Calling::TelegramConnectionsController
  before_action :ensure_connected

  def show
    render_login
  end

  # Asks Telegram for a new code
  def create
    login.request_code
    render_login
  end

  # login_code and not code, so the parameter filter keeps it out of the logs
  def update
    login.submit(params[:login_code].present? ? { code: params[:login_code].to_s } : { password: params.require(:password).to_s })
    render_login
  end

  private

  def ensure_connected
    head :not_found if @inbox.telegram_calling_connection.blank?
  end

  def login
    @login ||= ::Calling::Telegram::LoginService.new(connection: @inbox.telegram_calling_connection)
  end

  def render_login
    render json: login.status
  end
end
