class CreateCallingTelegramConnections < ActiveRecord::Migration[8.0]
  def change
    create_table :calling_telegram_connections do |t|
      t.references :account, null: false
      t.references :inbox, null: false, index: { unique: true }
      t.string :gateway_account_id, null: false, index: { unique: true }
      t.string :gateway_account_name
      t.text :api_token, null: false
      t.string :webhook_id, null: false, index: { unique: true }
      t.text :webhook_secret, null: false
      t.jsonb :provider_config, null: false, default: {}

      t.timestamps
    end
  end
end
