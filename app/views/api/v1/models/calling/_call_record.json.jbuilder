# [ALPHNOLOGY] a call of the Calls page (components-next/Calls/CallListItem.vue) and of helper/voice.js loadRingingCalls
json.id call.id
json.call_id call.provider_call_id
json.provider call.provider
json.direction call.incoming? ? 'inbound' : 'outbound'
json.status call.status
json.end_reason call.end_reason
json.duration_seconds call.duration_seconds
json.started_at call.started_at&.to_i
json.created_at call.created_at.to_i
json.message_id call.message_id
json.recording_url call.recording_url
json.transcript call.transcript
if call.contact.present?
  json.contact do
    json.id call.contact.id
    json.name call.contact.name
    json.phone_number call.contact.phone_number
    json.avatar call.contact.avatar_url
  end
else
  json.contact nil
end
if call.accepted_by_agent.present?
  json.agent do
    json.id call.accepted_by_agent.id
    json.name call.accepted_by_agent.available_name
    json.avatar call.accepted_by_agent.avatar_url
  end
else
  json.agent nil
end
json.inbox do
  json.id call.inbox.id
  json.name call.inbox.name
  json.channel_type call.inbox.channel_type
  json.medium call.inbox.channel.try(:medium)
end
json.conversation do
  json.id call.conversation.id
  json.display_id call.conversation.display_id
end
