# [ALPHNOLOGY] a WhatsApp call as the dashboard reads it (useWhatsappCallSession.js acceptIncomingCall)
json.id call.id
json.call_id call.provider_call_id
json.provider call.provider
json.direction call.direction
json.status call.status
json.end_reason call.end_reason
json.conversation_id call.conversation.display_id
json.inbox_id call.inbox_id
json.accepted_by_agent_id call.accepted_by_agent_id
json.started_at call.started_at&.to_i
json.duration_seconds call.duration_seconds
json.recording_enabled call.recording_enabled?
json.recording_url call.recording_url
# The offer an agent answers an inbound call with
if call.incoming? && call.status == 'ringing'
  json.sdp_offer call.sdp_offer
  json.ice_servers Calling::CallBroadcaster.ice_servers
end
