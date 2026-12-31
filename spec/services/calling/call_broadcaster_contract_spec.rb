# [ALPHNOLOGY] Pins the dashboard's calling contract that Octopus's own calling backend serves on Community
# Edition. An upstream sync that changes these URLs or cable events in the MIT frontend fails here, so the
# backend is updated with it instead of calls breaking silently.
require 'rails_helper'

RSpec.describe Calling::CallBroadcaster do
  def frontend(path)
    Rails.root.join('app/javascript/dashboard', path).read
  end

  def route_for(verb, path)
    Rails.application.routes.recognize_path(path, method: verb)
  end

  call_actions = {
    [:get, '/api/v1/accounts/1/whatsapp_calls/7'] => 'show',
    [:post, '/api/v1/accounts/1/whatsapp_calls/initiate'] => 'initiate',
    [:post, '/api/v1/accounts/1/whatsapp_calls/7/accept'] => 'accept',
    [:post, '/api/v1/accounts/1/whatsapp_calls/7/reject'] => 'reject',
    [:post, '/api/v1/accounts/1/whatsapp_calls/7/dismiss'] => 'dismiss',
    [:post, '/api/v1/accounts/1/whatsapp_calls/7/terminate'] => 'terminate',
    [:post, '/api/v1/accounts/1/whatsapp_calls/7/upload_recording'] => 'upload_recording'
  }

  inbox_actions = {
    [:post, 'enable_whatsapp_calling'] => %w[inbox_settings enable_whatsapp_calling],
    [:post, 'disable_whatsapp_calling'] => %w[inbox_settings disable_whatsapp_calling],
    [:post, 'set_inbound_calls'] => %w[inbox_settings set_inbound_calls],
    [:post, 'set_whatsapp_callback_permission'] => %w[inbox_settings set_whatsapp_callback_permission],
    [:post, 'set_call_recording'] => %w[inbox_settings set_call_recording],
    [:patch, 'call_routing'] => %w[inbox_settings call_routing],
    [:get, 'whatsapp_call_hours'] => %w[call_hours show],
    [:patch, 'whatsapp_call_hours'] => %w[call_hours update]
  }

  it 'still calls the whatsapp_calls endpoints from the dashboard' do
    api = frontend('api/channel/whatsapp/whatsappCallsAPI.js')
    %w[initiate accept reject dismiss terminate upload_recording].each do |action|
      expect(api).to include("/#{action}`"), "whatsappCallsAPI.js no longer calls #{action}"
    end
  end

  it 'still calls the inbox calling endpoints from the dashboard' do
    api = frontend('api/inboxes.js')
    inbox_actions.each_key do |(verb, action)|
      expect(api).to match(%r{axios\.#{verb}\(\s*`\$\{this\.url\}/\$\{inboxId\}/#{action}`}), "inboxes.js no longer #{verb}s #{action}"
    end
  end

  it 'still handles the voice_call cable events the backend broadcasts' do
    cable = frontend('helper/actionCable.js')
    events = described_class.constants.map { |name| described_class.const_get(name) }
                            .grep(String).grep(/\Avoice_call\./)
    expect(events).to contain_exactly('voice_call.incoming', 'voice_call.accepted', 'voice_call.ended',
                                      'voice_call.outbound_connected', 'voice_call.outbound_accepted')
    events.each { |event| expect(cable).to include("'#{event}'"), "actionCable.js no longer handles #{event}" }
  end

  context 'when enterprise is off' do
    before { skip 'routes belong to the enterprise edition' if ChatwootApp.enterprise? }

    it 'routes every whatsapp_calls action to our controller' do
      call_actions.each do |(verb, path), action|
        expect(route_for(verb, path)).to include(controller: 'api/v1/accounts/calling/whatsapp_calls', action: action)
      end
    end

    it 'routes every inbox calling action to our controllers' do
      inbox_actions.each do |(verb, action), (controller, controller_action)|
        expect(route_for(verb, "/api/v1/accounts/1/inboxes/3/#{action}"))
          .to include(controller: "api/v1/accounts/calling/#{controller}", action: controller_action)
      end
    end

    it 'routes the calls history to our controller' do
      expect(route_for(:get, '/api/v1/accounts/1/calls')).to include(controller: 'api/v1/accounts/calling/calls', action: 'index')
    end
  end
end
