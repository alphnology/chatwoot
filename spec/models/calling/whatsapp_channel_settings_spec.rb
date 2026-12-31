require 'rails_helper'

RSpec.describe Calling::WhatsappChannelSettings do
  let(:channel) do
    create(:channel_whatsapp, provider: 'whatsapp_cloud', provider_config: { 'calling_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end

  let(:invalid_message) { 'The missed-call message must be 1000 characters or fewer' }

  before { skip 'the enterprise edition owns the WhatsApp call settings' if ChatwootApp.enterprise? }

  # The provider_config errors once validated; the remote credential check is not what these examples are about
  def provider_config_errors(settings)
    channel.provider_config = channel.provider_config.merge(settings)
    allow(Whatsapp::Providers::WhatsappCloudService).to receive(:new)
      .and_return(instance_double(Whatsapp::Providers::WhatsappCloudService, validate_provider_config?: true))
    channel.valid?
    channel.errors[:provider_config]
  end

  it 'accepts the missed-call message the Calls tab saves' do
    expect(provider_config_errors('missed_call_message_enabled' => true, 'missed_call_message' => 'a' * 1000)).to be_empty
  end

  it 'rejects a missed-call message longer than the Calls tab allows' do
    expect(provider_config_errors('missed_call_message_enabled' => true, 'missed_call_message' => 'a' * 1001)).to include(invalid_message)
  end

  it 'rejects a missed-call switch that is not a boolean' do
    expect(provider_config_errors('missed_call_message_enabled' => 'yes')).to include(invalid_message)
  end

  it 'sends the default text while the saved message is empty' do
    channel.provider_config = channel.provider_config.merge('missed_call_message_enabled' => true, 'missed_call_message' => nil)

    expect(channel.missed_call_message_enabled?).to be(true)
    expect(channel.missed_call_message_text).to eq("Sorry we missed your call. Reply here and we'll get back to you as soon as we can.")
  end
end
