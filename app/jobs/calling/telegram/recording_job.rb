# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): copies a finished recording from the voice
# gateway to the call, where the conversation and the Calls page play it.
class Calling::Telegram::RecordingJob < ApplicationJob
  queue_as :low

  retry_on Calling::ProviderError, wait: :polynomially_longer, attempts: 8

  def perform(call_id)
    call = Calling::Call.find_by(id: call_id)
    return if call.blank? || call.recording.attached?

    Tempfile.create(['call-recording', '.wav'], binmode: true) do |file|
      call.provider_client.download_recording(call.provider_call_id, file)
      file.rewind
      call.recording.attach(io: file, filename: 'call-recording.wav', content_type: 'audio/wav')
    end
    # Changes the message, so its update event carries the call with its recording to the bubble
    call.sync_message!(recording_url: call.recording_url)
  end
end
