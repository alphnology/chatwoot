# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): an agent calls a WhatsApp contact
# (business-initiated-calls.md, part 2). The call is recorded before the Graph connect request so its id
# can travel as biz_opaque_callback_data, which finds it again if a webhook outruns the connect response.
class Calling::WhatsappOutboundCallService
  pattr_initialize [:conversation!, :user!, :sdp_offer!]

  def perform
    call = create_call
    begin
      meta_call_id = graph.connect(to: conversation.contact_inbox.source_id, sdp: sdp_offer, callback_data: call.id.to_s)
    rescue StandardError => e
      call.destroy!
      Calling::WhatsappCallPermissions.new(contact: conversation.contact, inbox: inbox).clear! if no_call_permission?(e)
      raise
    end
    record_connected(call, meta_call_id)
    call
  end

  private

  delegate :inbox, :account, to: :conversation

  def create_call
    Calling::Call.create!(
      account: account, inbox: inbox, conversation: conversation, contact: conversation.contact,
      provider: :whatsapp, direction: :outgoing, provider_call_id: Calling::Call.pending_provider_call_id,
      status: 'ringing', accepted_by_agent: user, meta: { 'recording_enabled' => inbox.channel.recording_enabled? }
    )
  end

  # Meta is the source of truth for the permission, so a stored one it refuses is stale
  def no_call_permission?(error)
    error.is_a?(Calling::WhatsappGraph::Error) && error.reason == :no_call_permission
  end

  # A webhook may already have adopted Meta's id or ended the call while the connect request was out
  def record_connected(call, meta_call_id)
    ActiveRecord::Base.transaction do
      call.lock!
      call.assign_provider_call_id(meta_call_id)
      call.update!(message: create_message(call))
    end
    # An end processed before the message existed was broadcast to no widget: repeat it for the one about to open
    Calling::CallBroadcaster.new(call).ended unless call.active?
  end

  # content_attributes.data mirrors the inbound voice_call message (dashboard/helper/voice.js)
  def create_message(call)
    conversation.messages.create!(
      account: account,
      inbox: inbox,
      message_type: :outgoing,
      content_type: :voice_call,
      sender: user,
      content: I18n.t("conversations.messages.voice_call.#{message_provider}"),
      content_attributes: {
        data: {
          call_id: call.provider_call_id, provider: message_provider, direction: 'outbound', status: call.status, end_reason: call.end_reason
        }
      }
    )
  end

  def message_provider
    'whatsapp'
  end

  def graph
    Calling::WhatsappGraph.new(inbox.channel)
  end
end
