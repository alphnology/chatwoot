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
    inbox { association(:channel_telegram_account).inbox }
    account { inbox.account }
    sequence(:phone_number) { |n| format('+1555%07d', n) }
    logged_in { true }
    gateway_account_id { SecureRandom.uuid }
    gateway_account_name { 'Support line' }
    webhook_id { SecureRandom.uuid }
    webhook_secret { SecureRandom.hex(32) }
  end
end
