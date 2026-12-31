# [ALPHNOLOGY] stubs of the Telegram voice gateway's API (Calling::Telegram::Gateway)
module VoiceGatewayHelpers
  GATEWAY_URL = 'http://gateway.test'.freeze

  def gateway_api(path)
    "#{GATEWAY_URL}/api/v1/#{path}"
  end

  def stub_gateway(verb, path, body = {}, status: 200)
    stub_request(verb, gateway_api(path)).to_return(status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  # The call as the gateway's API returns it
  def gateway_call(id, **changes)
    { id: id, peer_id: 777_001, caller: { name: 'Ana Pérez', username: 'anap' }, direction: 'INCOMING', state: 'RINGING', revision: 2 }.merge(changes)
  end

  def bring_online(account, user)
    OnlineStatusTracker.update_presence(account.id, 'User', user.id)
    OnlineStatusTracker.set_status(account.id, user.id, 'online')
  end
end
