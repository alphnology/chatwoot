require 'rails_helper'

RSpec.describe 'Super Admin Telegram Calls settings', type: :request do
  include VoiceGatewayHelpers

  let(:capabilities) { { login_api: true, browser_audio: true, webhook_delivery: true } }
  let(:address) { InstallationConfig.find_by(name: 'TELEGRAM_CALLING_GATEWAY_URL')&.value }

  before do
    skip 'Telegram calls are for the Community Edition' if ChatwootApp.enterprise?
    sign_in(create(:super_admin), scope: :super_admin)
    stub_gateway(:get, 'capabilities', capabilities)
    resolve('10.0.0.5')
  end

  def resolve(*addresses)
    allow(Addrinfo).to receive(:getaddrinfo).and_return(addresses.map { |address| Addrinfo.tcp(address, 0) })
  end

  def save(**changes)
    values = { TELEGRAM_CALLING_GATEWAY_URL: VoiceGatewayHelpers::GATEWAY_URL, TELEGRAM_CALLING_GATEWAY_TOKEN: 'gateway-token',
               TELEGRAM_CALLING_WEBHOOK_BASE_URL: '' }.merge(changes)
    post '/super_admin/app_config?config=telegram_calls', params: { app_config: values }
  end

  it 'saves an address and token the gateway answers to' do
    save

    expect(flash[:notice]).to be_present
    expect(address).to eq(VoiceGatewayHelpers::GATEWAY_URL)
    expect(Calling::Telegram::Gateway).to be_configured
    get '/super_admin/app_config?config=telegram_calls'
    expect(response.body).to include('Cotorra address')
  end

  it 'saves nothing when the gateway refuses the token, lacks a needed part or is no web address' do
    stub_gateway(:get, 'capabilities', { error: { message: 'invalid token' } }, status: 401)
    save
    expect(flash[:alert]).to eq(I18n.t('errors.telegram_calls.wrong_token'))

    stub_gateway(:get, 'capabilities', capabilities.merge(browser_audio: false))
    save
    expect(flash[:alert]).to include('browser_audio')

    save(TELEGRAM_CALLING_GATEWAY_URL: 'ftp://gateway.test')
    expect(flash[:alert]).to include('http')
    expect(address).to be_blank
  end

  it 'shows a refused address again, without the refused or the saved token' do
    configure_gateway
    stub_request(:get, 'http://other.test/api/v1/capabilities').to_return(status: 401)
    save(TELEGRAM_CALLING_GATEWAY_URL: 'http://other.test', TELEGRAM_CALLING_GATEWAY_TOKEN: 'refused-token')
    follow_redirect!

    fields = Nokogiri::HTML(response.body).css('input[name^="app_config"]').to_h { |field| [field['id'], field['value']] }
    expect(fields['app_config_TELEGRAM_CALLING_GATEWAY_URL']).to eq('http://other.test')
    expect(fields['app_config_TELEGRAM_CALLING_GATEWAY_TOKEN']).to be_blank
    expect(address).to eq(VoiceGatewayHelpers::GATEWAY_URL)
  end

  it 'needs https unless the address is private' do
    [%w[203.0.113.9], %w[10.0.0.5 203.0.113.9]].each do |addresses|
      resolve(*addresses)
      save
      expect(flash[:alert]).to eq(I18n.t('errors.telegram_calls.https_needed'))
    end
    expect(a_request(:any, /gateway.test/)).not_to have_been_made

    %w[127.0.0.1 ::1 fd00::5 100.100.1.2].each do |address|
      resolve(address)
      save
      expect(flash[:notice]).to be_present
    end
  end

  it 'takes any address with https' do
    resolve('203.0.113.9')
    stub_request(:get, 'https://voice.test/api/v1/capabilities')
      .to_return(body: capabilities.to_json, headers: { 'Content-Type' => 'application/json' })
    save(TELEGRAM_CALLING_GATEWAY_URL: 'https://voice.test')

    expect(address).to eq('https://voice.test')
  end

  it 'turns Telegram calls off when emptied' do
    configure_gateway
    save(TELEGRAM_CALLING_GATEWAY_URL: '', TELEGRAM_CALLING_GATEWAY_TOKEN: '')

    expect(Calling::Telegram::Gateway).not_to be_configured
  end
end
