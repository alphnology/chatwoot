# [ALPHNOLOGY] A Telegram account people call, logged in at the voice gateway (Calling::TelegramConnection), unlike
# Channel::Telegram, which is a bot. It only takes calls: the gateway has no messages yet.
#
# == Schema Information
#
# Table name: channel_telegram_account
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint           not null
#
# Indexes
#
#  index_channel_telegram_account_on_account_id  (account_id)
#
class Channel::TelegramAccount < ApplicationRecord
  include Channelable

  self.table_name = 'channel_telegram_account'

  def name
    'Telegram Calls'
  end
end
