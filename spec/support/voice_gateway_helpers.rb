# [ALPHNOLOGY] stubs of the Telegram voice gateway's API (Calling::Telegram::Gateway)
module VoiceGatewayHelpers
  GATEWAY_URL = 'http://gateway.test'.freeze

  # What a super admin saves (Super Admin > Settings > Telegram Calls)
  def configure_gateway
    { 'GATEWAY_URL' => GATEWAY_URL, 'GATEWAY_TOKEN' => 'gateway-token', 'WEBHOOK_BASE_URL' => 'http://chat.test/' }.each do |name, value|
      InstallationConfig.find_or_initialize_by(name: "TELEGRAM_CALLING_#{name}").update!(value: value, locked: false)
    end
    GlobalConfig.clear_cache
  end

  def gateway_api(path)
    "#{GATEWAY_URL}/api/v1/#{path}"
  end

  def stub_gateway(verb, path, body = {}, status: 200)
    stub_request(verb, gateway_api(path)).to_return(status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  # What the gateway is asked to set an account up, by step
  def stub_setup(id)
    {
      account: stub_gateway(:post, 'accounts', { id: id, revision: 1 }, status: 201),
      webhook: stub_gateway(:post, 'webhooks', {}, status: 201),
      login: stub_gateway(:post, "accounts/#{id}/auth/start", {}, status: 202)
    }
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
