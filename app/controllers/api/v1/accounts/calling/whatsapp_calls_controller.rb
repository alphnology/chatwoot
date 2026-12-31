# [ALPHNOLOGY] Octopus's own WhatsApp calling backend (Community Edition): the call actions the
# dashboard sends (dashboard/api/channel/whatsapp/whatsappCallsAPI.js).
class Api::V1::Accounts::Calling::WhatsappCallsController < Api::V1::Accounts::BaseController
  # Graph errors an agent can act on, with our own explanation (troubleshooting.md, calling error codes)
  GRAPH_ERROR_MESSAGE_KEYS = {
    receiver_uncallable: 'errors.whatsapp.calls.receiver_uncallable',
    duplicate_call: 'errors.whatsapp.calls.duplicate_call',
    business_initiated_call_limit: 'errors.whatsapp.calls.call_limit_reached',
    permanent_permission_exists: 'errors.whatsapp.calls.permanent_permission_exists'
  }.freeze

  # What the agent's browser records (useWhatsappCallSession.js stopRecorderAndUpload): OGG, or WebM when it can't remux
  RECORDING_CONTENT_TYPES = %w[audio/ogg audio/webm audio/opus].freeze
  RECORDING_MAX_SIZE = 100.megabytes

  before_action :fetch_call, except: [:initiate]

  rescue_from ::Calling::ProviderError, with: :render_error_message
  rescue_from ::Calling::WhatsappGraph::Error, with: :render_graph_error
  rescue_from ::Calling::WhatsappAgentCallService::NotActionable, with: :render_conflict
  rescue_from CustomExceptions::CallAlreadyAccepted, with: :render_conflict
  rescue_from ::Calling::WhatsappPermissionRequestService::WindowClosed,
              ::Calling::WhatsappCallConversationService::ContactUnreachable, with: :render_error_message

  def show
    render_call
  end

  # Calls the contact of a conversation, or of contact_id in inbox_id (useWhatsappCallSession.js initiateOutboundCall).
  # Without the contact's permission it asks for it instead and answers 422 with the request's status.
  def initiate
    return render_unprocessable(I18n.t('errors.whatsapp.calls.sdp_offer_required')) if params[:sdp_offer].blank?

    inbox = initiate_inbox
    return render_unprocessable(I18n.t('errors.whatsapp.calls.not_enabled')) unless whatsapp_voice_inbox?(inbox)

    @conversation = initiate_conversation(inbox)
    @call = ::Calling::WhatsappOutboundCallService.new(conversation: @conversation, user: Current.user, sdp_offer: params[:sdp_offer]).perform
    render_call
  rescue ::Calling::WhatsappGraph::Error => e
    raise unless e.reason == :no_call_permission

    request_call_permission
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

  # The recording of a call the agent took or placed, uploaded by their browser once it ends; a new upload replaces it
  def upload_recording
    return render_unprocessable(I18n.t('errors.whatsapp.calls.recording_disabled')) unless @call.recording_enabled?
    return render json: { error: I18n.t('errors.whatsapp.calls.recording_not_allowed') }, status: :forbidden unless own_call?

    recording = params[:recording]
    error = recording_error(recording)
    return render_unprocessable(error) if error

    @call.recording.attach(io: recording, filename: recording.original_filename, content_type: recording.content_type)
    # Changes the message, so its update event carries the call with the new recording to the bubble
    @call.sync_message!(recording_url: @call.recording_url)
    render_call
  end

  private

  def fetch_call
    @call = calls.where(account_id: Current.account.id).find(params[:id])
    authorize @call.conversation, :show?
  end

  def calls
    ::Calling::Call.whatsapp
  end

  def own_call?
    @call.accepted_by_agent_id == Current.user.id
  end

  def recording_error(recording)
    return I18n.t('errors.whatsapp.calls.no_recording') unless recording.is_a?(ActionDispatch::Http::UploadedFile)
    return if RECORDING_CONTENT_TYPES.include?(recording.content_type.to_s.split(';').first) && recording.size <= RECORDING_MAX_SIZE

    I18n.t('errors.whatsapp.calls.invalid_recording', max_size: RECORDING_MAX_SIZE / 1.megabyte)
  end

  def initiate_inbox
    if params[:conversation_id].present?
      @target_conversation = Current.account.conversations.find_by!(display_id: params[:conversation_id])
      authorize @target_conversation, :show?
      @target_conversation.inbox
    else
      inbox = Current.account.inboxes.find(params.require(:inbox_id))
      authorize inbox, :show?
      inbox
    end
  end

  def whatsapp_voice_inbox?(inbox)
    inbox.channel.is_a?(Channel::Whatsapp) && inbox.channel.voice_enabled?
  end

  def initiate_conversation(inbox)
    return @target_conversation if @target_conversation.present?

    contact = Current.account.contacts.find(params.require(:contact_id))
    ::Calling::WhatsappCallConversationService.new(contact: contact, inbox: inbox).perform
  end

  def request_call_permission
    status = ::Calling::WhatsappPermissionRequestService.new(conversation: @conversation, user: Current.user).perform
    render json: { status: status, conversation_id: @conversation.display_id, error: I18n.t("errors.whatsapp.calls.#{status}") },
           status: :unprocessable_entity
  end

  def call_service
    ::Calling::WhatsappAgentCallService.new(call: @call, user: Current.user)
  end

  def render_call
    render 'api/v1/accounts/calling/whatsapp_calls/show'
  end

  def render_graph_error(error)
    message_key = GRAPH_ERROR_MESSAGE_KEYS[error.reason]
    message = message_key.present? ? I18n.t(message_key) : error.message
    render json: { error: message, code: error.code }, status: :unprocessable_entity
  end

  def render_error_message(error)
    render_unprocessable(error.message)
  end

  def render_unprocessable(message)
    render json: { error: message }, status: :unprocessable_entity
  end

  # 409 tells the dashboard the call is gone or someone else has it, so it drops the card
  def render_conflict(error)
    render json: { error: error.message }, status: :conflict
  end
end
