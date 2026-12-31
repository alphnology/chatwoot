# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the voice_call.* cable events the
# dashboard handles in dashboard/helper/actionCable.js.
class Calling::CallBroadcaster
  INCOMING = 'voice_call.incoming'.freeze
  ACCEPTED = 'voice_call.accepted'.freeze
  ENDED = 'voice_call.ended'.freeze
  OUTBOUND_CONNECTED = 'voice_call.outbound_connected'.freeze
  OUTBOUND_ACCEPTED = 'voice_call.outbound_accepted'.freeze

  # RTCIceServer objects the browser answers an inbound call with (useWhatsappCallSession.js buildPeerConnection)
  DEFAULT_ICE_SERVERS = [{ 'urls' => 'stun:stun.l.google.com:19302' }].freeze

  def self.ice_servers
    configured = ENV.fetch('WHATSAPP_CALLING_ICE_SERVERS', nil)
    configured.present? ? JSON.parse(configured) : DEFAULT_ICE_SERVERS
  end

  def initialize(call)
    @call = call
  end

  # Rings only the given agents: each gets the SDP offer it answers with
  def incoming(user_ids)
    tokens = User.where(id: user_ids).pluck(:pubsub_token)
    payload = event_payload.merge(
      sdp_offer: call.sdp_offer,
      ice_servers: self.class.ice_servers,
      recording_enabled: call.recording_enabled?,
      caller: caller_payload
    )
    broadcast(tokens, INCOMING, payload)
  end

  # Every agent of the inbox, so other agents and tabs stop ringing
  def accepted
    broadcast(inbox_user_tokens, ACCEPTED, event_payload.merge(accepted_by_agent_id: call.accepted_by_agent_id))
  end

  # The contact's SDP answer of a business-initiated call, for the agent who placed it (all their tabs)
  def outbound_connected(sdp_answer)
    broadcast(initiator_tokens, OUTBOUND_CONNECTED, event_payload.merge(sdp_answer: sdp_answer))
  end

  # The contact picked up a business-initiated call
  def outbound_accepted
    broadcast(initiator_tokens, OUTBOUND_ACCEPTED, event_payload)
  end

  def ended
    broadcast(inbox_user_tokens, ENDED, event_payload.merge(end_reason: call.end_reason))
  end

  private

  attr_reader :call

  def event_payload
    {
      id: call.id,
      call_id: call.provider_call_id,
      provider: call.provider,
      status: call.status,
      conversation_id: call.conversation.display_id,
      inbox_id: call.inbox_id,
      account_id: call.account_id
    }
  end

  # Same shape as the snapshot dashboard/helper/voice.js takes from the call's message sender
  def caller_payload
    contact = call.contact
    {
      name: contact.name,
      phone: contact.phone_number,
      avatar: contact.avatar_url,
      additionalAttributes: contact.additional_attributes || {}
    }
  end

  # Inbox members and administrators, as ActionCableListener reaches a conversation's agents, and the agents
  # the call rang, who can also reach it through the conversation's team
  def inbox_user_tokens
    (call.inbox.members.pluck(:pubsub_token) + call.account.administrators.pluck(:pubsub_token) +
      User.where(id: call.rung_user_ids).pluck(:pubsub_token)).uniq
  end

  def initiator_tokens
    User.where(id: call.accepted_by_agent_id).pluck(:pubsub_token)
  end

  def broadcast(tokens, event_name, payload)
    return if tokens.blank?

    ActionCableBroadcastJob.perform_later(tokens, event_name, payload)
  end
end
