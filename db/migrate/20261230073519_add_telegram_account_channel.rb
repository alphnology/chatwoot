class AddTelegramAccountChannel < ActiveRecord::Migration[8.0]
  def change
    create_table :channel_telegram_account do |t|
      t.references :account, null: false

      t.timestamps
    end

    change_table :calling_telegram_connections, bulk: true do |t|
      # One token for the installation replaces a token per inbox (TELEGRAM_CALLING_GATEWAY_TOKEN)
      t.remove :api_token, type: :text
      t.string :phone_number, index: { unique: true }
      t.boolean :logged_in, null: false, default: false
    end
  end
end
