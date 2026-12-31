require 'rails_helper'

RSpec.describe 'Telegram account channel API', type: :request do
  include VoiceGatewayHelpers

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:gateway_account_id) { SecureRandom.uuid }

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    configure_gateway
    account.enable_features!('telegram_calls')
    stub_setup(gateway_account_id)
  end

  def create_inbox(user: admin, **params)
    post "/api/v1/accounts/#{account.id}/channels/telegram_account_channel",
         params: { name: 'Phone support', phone_number: '+15550100123', **params }, headers: user.create_new_auth_token, as: :json
  end

  it 'creates an inbox whose account still has to log in' do
    create_inbox

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('name' => 'Phone support', 'channel_type' => 'Channel::TelegramAccount',
                                            'reauthorization_required' => true, 'telegram_calling_account' => '+15550100123')
    expect(account.inboxes.last.telegram_calling_connection.gateway_account_id).to eq(gateway_account_id)
  end

  it 'creates nothing when the gateway refuses the account or the number is wrong' do
    stub_gateway(:post, 'accounts', { error: { message: 'no' } }, status: 403)

    expect { create_inbox }.not_to change(Inbox, :count)
    expect(response).to have_http_status(:unprocessable_entity)
    expect { create_inbox(phone_number: '123') }.not_to change(Inbox, :count)
    expect(response.parsed_body['message']).to include('country code')
  end

  it 'goes on with an unfinished setup of the number, and refuses one that is in use' do
    create_inbox
    inbox = account.inboxes.last

    expect { create_inbox(name: 'Sales', phone_number: '+1 555 010 0123') }.not_to change(Inbox, :count)
    expect(response.parsed_body).to include('id' => inbox.id, 'name' => 'Sales')

    create(:inbox_member, inbox: inbox, user: admin)
    expect { create_inbox }.not_to change(Inbox, :count)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['message']).to include('already used by another inbox')
  end

  it 'does not go on with a setup of another account' do
    create(:calling_telegram_connection, phone_number: '+15550100123')

    expect { create_inbox }.not_to change(Inbox, :count)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'is for administrators of accounts that have the feature' do
    create_inbox(user: create(:user, account: account, role: :agent))
    expect(response).to have_http_status(:unauthorized)

    account.disable_features!('telegram_calls')
    create_inbox
    expect(response).to have_http_status(:unprocessable_entity)
    expect(account.inboxes).to be_empty
  end
end
