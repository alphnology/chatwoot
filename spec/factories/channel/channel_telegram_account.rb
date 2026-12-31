# [ALPHNOLOGY] a Telegram Calls inbox
FactoryBot.define do
  factory :channel_telegram_account, class: 'Channel::TelegramAccount' do
    account { association(:account).tap { |account| account.enable_features!('telegram_calls') } }

    after(:create) do |channel|
      create(:inbox, channel: channel, account: channel.account)
    end
  end
end
