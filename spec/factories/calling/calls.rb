# [ALPHNOLOGY] factory for Octopus's own calling model (Calling::Call)
FactoryBot.define do
  factory :calling_call, class: 'Calling::Call' do
    association :conversation
    account { conversation.account }
    inbox { conversation.inbox }
    contact { conversation.contact }
    provider { :whatsapp }
    direction { :incoming }
    status { 'ringing' }
    sequence(:provider_call_id) { |n| "wacid.#{SecureRandom.hex(10)}#{n}" }
  end

  factory :calling_telegram_connection, class: 'Calling::TelegramConnection' do
    inbox { association(:channel_api).inbox }
    account { inbox.account }
    api_token { 'gateway-token' }
    gateway_account_id { SecureRandom.uuid }
    gateway_account_name { 'Support line' }
    webhook_id { SecureRandom.uuid }
    webhook_secret { SecureRandom.hex(32) }
  end
end
