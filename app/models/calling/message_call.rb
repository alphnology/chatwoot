# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): links a voice_call message to its
# Calling::Call, so the message payloads carry the `call` object the dashboard reads (the message
# jbuilder already renders it, push_event_data adds it here for the cable events).
module Calling::MessageCall
  def self.prepended(base)
    base.has_one :call, class_name: 'Calling::Call', foreign_key: :message_id, inverse_of: :message, dependent: :nullify
  end

  def push_event_data
    data = super
    data[:call] = call.push_event_data if voice_call? && call.present?
    data
  end
end
