require 'rails_helper'

RSpec.describe 'Calling WhatsApp call hours API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud',
                              provider_config: { 'calling_enabled' => true, 'business_hours_calls_enabled' => true },
                              sync_templates: false, validate_provider_config: false)
  end
  let(:inbox) { channel.inbox }
  let(:url) { "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}/whatsapp_call_hours" }
  let(:settings_url) { 'https://graph.facebook.com/v22.0/123456789/settings' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:pushed_call_hours) { [] }
  # The inbox's default business hours (OutOfOffisable::DEFAULT_WORKING_HOURS) as Meta's weekly_operating_hours
  let(:weekdays) do
    %w[MONDAY TUESDAY WEDNESDAY THURSDAY FRIDAY].map { |day| { 'day_of_week' => day, 'open_time' => '0900', 'close_time' => '1700' } }
  end

  before do
    account.enable_features!('channel_voice')
    inbox.update!(working_hours_enabled: true, timezone: 'America/Mexico_City')
  end

  def stub_meta_call_hours(call_hours)
    stub_request(:get, settings_url).to_return(status: 200, body: { calling: { status: 'ENABLED', call_hours: call_hours }.compact }.to_json,
                                               headers: json_headers)
  end

  # Records the call_hours of each settings update sent to Meta
  def stub_push
    stub_request(:post, settings_url).to_return do |request|
      pushed_call_hours << JSON.parse(request.body).dig('calling', 'call_hours')
      { status: 200, body: { success: true }.to_json, headers: json_headers }
    end
  end

  describe 'GET /api/v1/accounts/{account.id}/inboxes/{id}/whatsapp_call_hours' do
    it 'matches when Meta enforces the inbox business hours' do
      stub_meta_call_hours({ 'status' => 'ENABLED', 'timezone_id' => 'America/Mexico_City', 'weekly_operating_hours' => weekdays.reverse })

      get url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['matches_whatsapp']).to be(true)
    end

    it 'does not match when Meta uses other hours' do
      stub_meta_call_hours({ 'status' => 'ENABLED', 'timezone_id' => 'America/Mexico_City', 'weekly_operating_hours' => weekdays.first(2) })

      get url, headers: admin.create_new_auth_token, as: :json

      expect(response.parsed_body['matches_whatsapp']).to be(false)
    end

    it 'does not match when Meta still enforces hours the inbox does not apply' do
      channel.update!(provider_config: channel.provider_config.merge('business_hours_calls_enabled' => false))
      stub_meta_call_hours({ 'status' => 'ENABLED', 'timezone_id' => 'America/Mexico_City', 'weekly_operating_hours' => weekdays })

      get url, headers: admin.create_new_auth_token, as: :json

      expect(response.parsed_body['matches_whatsapp']).to be(false)
    end

    it 'returns 422 when Meta fails' do
      stub_request(:get, settings_url).to_return(status: 500, body: { error: { message: 'Service unavailable' } }.to_json, headers: json_headers)

      get url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'rejects an agent' do
      get url, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'PATCH /api/v1/accounts/{account.id}/inboxes/{id}/whatsapp_call_hours' do
    it "pushes the inbox hours to Meta and keeps Meta's upcoming holidays" do
      travel_to Time.zone.parse('2026-12-11 12:00:00') do
        stub_meta_call_hours({ 'status' => 'DISABLED', 'holiday_schedule' => [
                               { 'date' => '2026-12-01', 'start_time' => '0000', 'end_time' => '2359' },
                               { 'date' => '2026-12-25', 'start_time' => '0000', 'end_time' => '2359' }
                             ] })
        stub_push

        patch url, headers: admin.create_new_auth_token, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body['matches_whatsapp']).to be(true)
        expect(pushed_call_hours).to contain_exactly(
          'status' => 'ENABLED', 'timezone_id' => 'America/Mexico_City', 'weekly_operating_hours' => weekdays,
          'holiday_schedule' => [{ 'date' => '2026-12-25', 'start_time' => '0000', 'end_time' => '2359' }]
        )
      end
    end

    it 'sends an open-all-day day as 0000 to 2359' do
      inbox.working_hours.find_by(day_of_week: 6).update!(closed_all_day: false, open_all_day: true)
      stub_meta_call_hours(nil)
      stub_push

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(pushed_call_hours.sole['weekly_operating_hours']).to include('day_of_week' => 'SATURDAY', 'open_time' => '0000', 'close_time' => '2359')
    end

    it "turns Meta's hours off when the inbox does not apply them" do
      channel.update!(provider_config: channel.provider_config.merge('business_hours_calls_enabled' => false))
      stub_meta_call_hours({ 'status' => 'ENABLED', 'timezone_id' => 'Asia/Singapore', 'weekly_operating_hours' => weekdays.first(1) })
      stub_push

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(pushed_call_hours).to contain_exactly('status' => 'DISABLED', 'timezone_id' => 'Asia/Singapore',
                                                   'weekly_operating_hours' => weekdays.first(1), 'holiday_schedule' => [])
    end

    it 'changes nothing at Meta when there is nothing to turn off' do
      channel.update!(provider_config: channel.provider_config.merge('business_hours_calls_enabled' => false))
      stub_meta_call_hours(nil)

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(WebMock).not_to have_requested(:post, settings_url)
    end

    it 'returns 422 without calling Meta when the inbox is closed every day' do
      inbox.working_hours.each { |working_hour| working_hour.update!(closed_all_day: true) }
      stub_meta_call_hours(nil)

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.call_hours.no_open_days'))
      expect(WebMock).not_to have_requested(:post, settings_url)
    end

    it 'returns 422 for more than two ranges on a day' do
      2.times { inbox.working_hours.create!(day_of_week: 1, open_hour: 18, open_minutes: 0, close_hour: 19, close_minutes: 0) }
      stub_meta_call_hours(nil)

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.call_hours.too_many_entries', max: 2))
    end

    it 'returns 422 for overlapping ranges on a day' do
      inbox.working_hours.create!(day_of_week: 1, open_hour: 16, open_minutes: 0, close_hour: 19, close_minutes: 0)
      stub_meta_call_hours(nil)

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.call_hours.overlapping'))
    end

    it 'returns 422 for more than 20 holidays' do
      travel_to Time.zone.parse('2026-12-11 12:00:00') do
        holidays = (1..21).map { |day| { 'date' => "2027-01-#{day.to_s.rjust(2, '0')}", 'start_time' => '0000', 'end_time' => '2359' } }
        stub_meta_call_hours({ 'status' => 'ENABLED', 'holiday_schedule' => holidays })

        patch url, headers: admin.create_new_auth_token, as: :json

        expect(response.parsed_body['message']).to eq(I18n.t('errors.whatsapp.calls.call_hours.too_many_holidays', max: 20))
      end
    end

    it 'returns 422 with the Meta message when Meta rejects the hours' do
      stub_meta_call_hours(nil)
      stub_request(:post, settings_url).to_return(status: 400, body: { error: { message: 'Timezone is invalid', code: 100 } }.to_json,
                                                  headers: json_headers)

      patch url, headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body['message']).to eq('Timezone is invalid')
    end
  end
end
