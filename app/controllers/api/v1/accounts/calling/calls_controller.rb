# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the account's call history for the Calls
# page (dashboard/stores/callHistory.js) and the calls still ringing after a page load (helper/voice.js
# loadRingingCalls). Agents see the calls of their inboxes; administrators see every call.
class Api::V1::Accounts::Calling::CallsController < Api::V1::Accounts::BaseController
  class InvalidFilter < StandardError; end

  RESULTS_PER_PAGE = 25
  # The direction values the dashboard filters by (components-next/message/constants.js VOICE_CALL_DIRECTION)
  DIRECTIONS = { 'inbound' => :incoming, 'outbound' => :outgoing }.freeze

  rescue_from InvalidFilter, with: :render_invalid_filter

  def index
    @calls = filtered_calls.latest_first.order(id: :desc).page(current_page).per(RESULTS_PER_PAGE).includes(
      :conversation, { accepted_by_agent: { avatar_attachment: :blob } }, { contact: { avatar_attachment: :blob } },
      { inbox: :channel }, { recording_attachment: :blob }
    )
  end

  private

  def filtered_calls
    ::Calling::Call.where(account_id: Current.account.id, inbox_id: Current.user.assigned_inboxes.select(:id)).where(filters)
  end

  def filters
    {
      status: filter_param(:status, ::Calling::Call::STATUSES),
      direction: DIRECTIONS[filter_param(:direction, DIRECTIONS.keys)],
      inbox_id: params[:inbox_id].presence,
      accepted_by_agent_id: params[:agent_id].presence
    }.compact
  end

  def filter_param(key, allowed)
    return if params[key].blank?
    return params[key] if allowed.include?(params[key])

    raise InvalidFilter, I18n.t('errors.whatsapp.calls.invalid_filter', param: key)
  end

  def current_page
    [params[:page].to_i, 1].max
  end

  def render_invalid_filter(error)
    render json: { error: error.message }, status: :unprocessable_entity
  end
end
