# [ALPHNOLOGY] Octopus's own WhatsApp calling implementation (Community Edition): the Calling API
# settings a WhatsApp Cloud provider service exposes. Channel::Whatsapp#enable_voice_calling! calls
# update_calling_status. Both raise Calling::WhatsappGraph::Error when Meta rejects the change.
module Calling::WhatsappCloudSettings
  def update_calling_status(status)
    Calling::WhatsappGraph.new(whatsapp_channel).update_calling_settings(status: status)
  end

  def update_callback_permission_status(status)
    Calling::WhatsappGraph.new(whatsapp_channel).update_calling_settings(callback_permission_status: status)
  end
end
