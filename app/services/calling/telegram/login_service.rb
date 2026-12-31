# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): logs an inbox's account in to Telegram through
# the voice gateway. The code and the two-step password only pass through: they are never saved or logged.
class Calling::Telegram::LoginService
  CONNECTED = 'CONNECTED'.freeze
  NOT_STARTED = 'NOT_STARTED'.freeze

  pattr_initialize [:connection!]

  # status is the gateway's (docs/telegram/telegram-login.md there), or NOT_STARTED when a code must be asked for
  def status
    return { status: CONNECTED } if connection.refresh_login == CONNECTED

    login = gateway.login(account_id)
    # That login worked, and Telegram ended it since
    return { status: NOT_STARTED, code_wait: code_wait(login) } if login.nil? || login['status'] == CONNECTED

    { status: login['status'], error_code: login['error_code'], checking: login['submission_pending'], code_wait: code_wait(login) }
  end

  def request_code
    gateway.start_login(account_id)
  end

  # secret: { code: } or { password: }
  def submit(secret)
    login = gateway.login(account_id)
    raise Calling::ProviderError, I18n.t('errors.telegram_calls.no_login') if login.nil?

    gateway.submit_login(account_id, login['id'], secret)
  end

  private

  # Seconds until the gateway takes another request for a code
  def code_wait(login)
    next_request_at = login && login['next_request_at']
    next_request_at ? [(Time.zone.parse(next_request_at) - Time.current).ceil, 0].max : 0
  end

  delegate :gateway, to: :connection

  def account_id
    connection.gateway_account_id
  end
end
