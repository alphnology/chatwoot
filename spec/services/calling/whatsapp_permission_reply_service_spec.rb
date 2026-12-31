require 'rails_helper'

# Driven through the WhatsApp Cloud incoming message service, where call_permission_reply messages arrive
RSpec.describe Calling::WhatsappPermissionReplyService do
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:inbox) { channel.inbox }
  let(:sender_number) { '16315553602' }
  let(:contact) { create(:contact, account: inbox.account, name: 'Pablo Morales', phone_number: "+#{sender_number}") }
  let(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: inbox, source_id: sender_number) }
  let!(:conversation) { create(:conversation, account: inbox.account, inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:expiration) { 7.days.from_now.to_i }
  let(:permissions) { contact.reload.additional_attributes['whatsapp_call_permissions'] }

  after do
    Redis::Alfred.scan_each(match: 'MESSAGE_SOURCE_KEY::*') { |key| Redis::Alfred.delete(key) }
  end

  # A `messages` webhook with one call_permission_reply, as in Meta's user call permissions guide
  def deliver(reply, context: { from: sender_number, id: 'wamid.gBGGFlaCmZ9plHrf2Mh-o' }, id: 'wamid.sH0kFlaCGg0xcvZbgmg90lHrg2dL')
    message = { from: sender_number, id: id, timestamp: Time.current.to_i.to_s, type: 'interactive',
                interactive: { type: 'call_permission_reply', call_permission_reply: reply } }
    message[:context] = context if context
    params = { object: 'whatsapp_business_account', entry: [{ changes: [{ field: 'messages', value: {
      messaging_product: 'whatsapp', metadata: { phone_number_id: '123456789' },
      contacts: [{ profile: { name: 'Pablo Morales' }, wa_id: sender_number }], messages: [message]
    } }] }] }.with_indifferent_access
    Whatsapp::IncomingMessageWhatsappCloudService.new(inbox: inbox, params: params).perform
  end

  def last_message
    conversation.messages.last
  end

  it 'stores a temporary permission with its expiry and records it as an activity' do
    deliver({ response: 'accept', is_permanent: false, expiration_timestamp: expiration.to_s, response_source: 'user_action' })

    expect(permissions).to eq(inbox.id.to_s => { 'permanent' => false, 'expires_at' => Time.zone.at(expiration).iso8601 })
    expect(last_message).to have_attributes(message_type: 'activity', content: 'Pablo Morales allowed calls for 7 days.',
                                            source_id: 'wamid.sH0kFlaCGg0xcvZbgmg90lHrg2dL')
    expect(last_message.content_attributes['whatsapp_call_permission_reply']).to include(
      'response' => 'accept', 'is_permanent' => false, 'response_source' => 'user_action', 'context_id' => 'wamid.gBGGFlaCmZ9plHrf2Mh-o'
    )
  end

  it 'stores a permanent permission' do
    deliver({ response: 'accept', is_permanent: true, response_source: 'user_action' })

    expect(permissions).to eq(inbox.id.to_s => { 'permanent' => true, 'expires_at' => nil })
    expect(last_message.content).to eq('Pablo Morales allowed calls at any time.')
  end

  it 'clears the permission when the contact declines' do
    contact.update!(additional_attributes: { 'whatsapp_call_permissions' => { inbox.id.to_s => { 'permanent' => true } } })

    deliver({ response: 'reject', response_source: 'user_action' })

    expect(permissions).to eq({})
    expect(last_message).to have_attributes(message_type: 'activity', content: 'Pablo Morales declined calls.')
  end

  it 'clears the permission Meta revokes after unanswered calls' do
    contact.update!(additional_attributes: { 'whatsapp_call_permissions' => { inbox.id.to_s => { 'permanent' => false } } })

    deliver({ response: 'reject', response_source: 'automatic' }, context: nil)

    expect(permissions).to eq({})
    expect(last_message.content).to eq(
      'Calls to Pablo Morales are no longer allowed: WhatsApp revoked the permission after unanswered calls.'
    )
  end

  it 'stores the automatic callback permission of a call the contact placed' do
    deliver({ response: 'accept', is_permanent: false, expiration_timestamp: expiration.to_s, response_source: 'automatic' },
            context: { from: sender_number, id: 'wacid.gBGGF4lasdnlasdHrf2Mh-o' })

    expect(permissions[inbox.id.to_s]).to include('permanent' => false)
    expect(last_message.content).to eq('Pablo Morales called, so calls to them are allowed for 7 days.')
    expect(last_message.content_attributes['whatsapp_call_permission_reply']).to include('context_id' => 'wacid.gBGGF4lasdnlasdHrf2Mh-o')
  end

  describe 'the automatic callback permission of each call' do
    let(:automatic) { { response: 'accept', is_permanent: false, expiration_timestamp: expiration.to_s, response_source: 'automatic' } }

    def deliver_after_call(reply, id)
      deliver(reply, context: { from: sender_number, id: "wacid.#{id}" }, id: "wamid.#{id}")
    end

    it 'is recorded once while an earlier one still holds, and extends it silently' do
      deliver_after_call(automatic.merge(expiration_timestamp: 2.days.from_now.to_i.to_s), 'first')

      expect { deliver_after_call(automatic, 'second') }.not_to change(conversation.messages, :count)
      expect(permissions[inbox.id.to_s]['expires_at']).to eq(Time.zone.at(expiration).iso8601)
    end

    it 'is recorded again once the earlier one expired' do
      contact.update!(additional_attributes: { 'whatsapp_call_permissions' => {
                        inbox.id.to_s => { 'permanent' => false, 'expires_at' => 1.hour.ago.iso8601 }
                      } })

      expect { deliver_after_call(automatic, 'renewed') }.to change(conversation.messages, :count).by(1)
    end

    it 'is not recorded while calls are allowed permanently' do
      contact.update!(additional_attributes: { 'whatsapp_call_permissions' => { inbox.id.to_s => { 'permanent' => true } } })

      expect { deliver_after_call(automatic, 'permanent') }.not_to change(conversation.messages, :count)
    end

    it 'leaves an automatic revoke of no permission unrecorded' do
      expect { deliver({ response: 'reject', response_source: 'automatic' }, context: nil) }.not_to change(conversation.messages, :count)
    end
  end

  it 'records the contact answering a request even while a permission holds' do
    contact.update!(additional_attributes: { 'whatsapp_call_permissions' => {
                      inbox.id.to_s => { 'permanent' => false, 'expires_at' => 3.days.from_now.iso8601 }
                    } })

    deliver({ response: 'accept', is_permanent: false, expiration_timestamp: expiration.to_s, response_source: 'user_action' })

    expect(last_message.content).to eq('Pablo Morales allowed calls for 7 days.')
  end

  it 'keeps the permissions other inboxes got' do
    contact.update!(additional_attributes: { 'whatsapp_call_permissions' => { '999' => { 'permanent' => true } }, 'city' => 'Lima' })

    deliver({ response: 'accept', is_permanent: true, response_source: 'user_action' })

    expect(contact.reload.additional_attributes).to include('city' => 'Lima')
    expect(permissions.keys).to contain_exactly('999', inbox.id.to_s)
  end

  it 'records a repeated webhook once' do
    reply = { response: 'accept', is_permanent: true, response_source: 'user_action' }

    expect do
      deliver(reply)
      deliver(reply)
    end.to change(conversation.messages, :count).by(1)
  end

  it 'leaves other interactive replies as contact messages' do
    params = { object: 'whatsapp_business_account', entry: [{ changes: [{ field: 'messages', value: {
      messaging_product: 'whatsapp', contacts: [{ profile: { name: 'Pablo Morales' }, wa_id: sender_number }],
      messages: [{ from: sender_number, id: 'wamid.button', timestamp: Time.current.to_i.to_s, type: 'interactive',
                   interactive: { type: 'button_reply', button_reply: { id: 'yes', title: 'Yes' } } }]
    } }] }] }.with_indifferent_access

    Whatsapp::IncomingMessageWhatsappCloudService.new(inbox: inbox, params: params).perform

    expect(last_message).to have_attributes(message_type: 'incoming', content: 'Yes', sender: contact)
    expect(contact.reload.additional_attributes).not_to have_key('whatsapp_call_permissions')
  end
end
