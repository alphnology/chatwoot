# [ALPHNOLOGY] Octopus's own WhatsApp calling implementation (Community Edition), written from
# Meta's Calling API docs. It maps the existing MIT `calls` table.
#
# == Schema Information
#
# Table name: calls
#
#  id                   :bigint           not null, primary key
#  direction            :integer          not null
#  duration_seconds     :integer
#  end_reason           :string
#  meta                 :jsonb
#  provider             :integer          default("twilio"), not null
#  ring_state           :jsonb            not null
#  started_at           :datetime
#  status               :string           default("ringing"), not null
#  transcript           :text
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  accepted_by_agent_id :bigint
#  account_id           :bigint           not null
#  contact_id           :bigint           not null
#  conversation_id      :bigint           not null
#  inbox_id             :bigint           not null
#  message_id           :bigint
#  provider_call_id     :string           not null
#
# Indexes
#
#  index_calls_on_account_id_and_contact_id                (account_id,contact_id)
#  index_calls_on_account_id_and_conversation_id           (account_id,conversation_id)
#  index_calls_on_account_id_and_created_at                (account_id,created_at)
#  index_calls_on_message_id                               (message_id)
#  index_calls_on_provider_and_provider_call_id            (provider,provider_call_id) UNIQUE
#  index_calls_ringing_on_provider_and_created_at          (provider,created_at) WHERE ((status)::text = 'ringing'::text)
#
class Calling::Call < ApplicationRecord
  include Rails.application.routes.url_helpers

  self.table_name = 'calls'

  # Display values the dashboard renders (components-next/message/constants.js VOICE_CALL_STATUS)
  STATUSES = %w[ringing in-progress completed no-answer failed rejected].freeze
  ACTIVE_STATUSES = %w[ringing in-progress].freeze
  # A business-initiated call is recorded before Meta returns its call id, under this placeholder id
  PENDING_PROVIDER_CALL_ID_PREFIX = 'pending.'.freeze

  enum :provider, { twilio: 0, whatsapp: 1, telegram: 2 }
  enum :direction, { incoming: 0, outgoing: 1 }

  belongs_to :account
  belongs_to :inbox
  belongs_to :conversation
  belongs_to :contact
  belongs_to :message, optional: true
  belongs_to :accepted_by_agent, class_name: 'User', optional: true

  has_one_attached :recording

  validates :provider_call_id, presence: true, uniqueness: { scope: :provider }
  validates :provider, presence: true
  validates :direction, presence: true
  validates :status, inclusion: { in: STATUSES }

  after_commit :assign_conversation, on: %i[create update], if: :saved_change_to_status?

  scope :ringing, -> { where(status: 'ringing') }
  # Bounded, so a call whose end was never reported doesn't count as ringing forever
  scope :ringing_now, -> { incoming.ringing.where(created_at: Calling::WhatsappRingService::MAX_RING_DURATION.ago..) }
  scope :active, -> { where(status: ACTIVE_STATUSES) }
  scope :latest_first, -> { order(created_at: :desc) }

  # The call a WhatsApp `calls` webhook event is about. A business-initiated call can still carry its
  # placeholder id, so it is also found by the biz_opaque_callback_data it was started with (its id).
  def self.find_whatsapp_event_call(inbox, provider_call_id, callback_data)
    calls = whatsapp.where(inbox_id: inbox.id)
    call = calls.find_by(provider_call_id: provider_call_id)
    return call if call.present?

    call_id = Integer(callback_data.to_s, 10, exception: false)
    calls.outgoing.find_by(id: call_id) if call_id.present?
  end

  def self.pending_provider_call_id
    "#{PENDING_PROVIDER_CALL_ID_PREFIX}#{SecureRandom.uuid}"
  end

  def active?
    ACTIVE_STATUSES.include?(status)
  end

  # When an answered call ended: its start plus Meta's duration, or its last change when Meta sent no timing
  def ended_at
    return if active? || started_at.blank?

    duration_seconds.present? ? started_at + duration_seconds.seconds : updated_at
  end

  # Agents an inbound call rang, including those who dismissed it (the voice_call message data)
  def rung_user_ids
    data = message&.content_attributes&.dig('data') || {}
    Array(data['ring_user_ids']) | Array(data['dismissed_user_ids'])
  end

  # Agents an inbound call still rings for
  def ringing_user_ids
    Array(message&.content_attributes&.dig('data', 'ring_user_ids'))
  end

  def pending_provider_call_id?
    provider_call_id.start_with?(PENDING_PROVIDER_CALL_ID_PREFIX)
  end

  # Replaces the placeholder id once Meta's call id is known (from the connect response or a webhook)
  def assign_provider_call_id(meta_call_id)
    self.provider_call_id = meta_call_id if pending_provider_call_id? && meta_call_id.present?
  end

  # The SDP offer of an inbound WhatsApp call, kept while the call can still be answered
  def sdp_offer
    meta&.dig('sdp_offer')
  end

  # Whether the agent's browser records this call: the inbox setting when the call was created
  def recording_enabled?
    meta&.dig('recording_enabled') == true
  end

  # Whether the voice gateway records this Telegram call: the inbox setting when the call was created
  def recorded_by_gateway?
    meta&.dig('gateway_recording') == true
  end

  # What rejects and hangs up this call
  def provider_client
    telegram? ? inbox.telegram_calling_connection.gateway : Calling::WhatsappGraph.new(inbox.channel)
  end

  def recording_url
    recording.attached? ? url_for(recording) : nil
  end

  # The `call` object of a voice_call message (dashboard/helper/voice.js and bubbles/VoiceCall.vue read it)
  def push_event_data
    {
      id: id,
      provider_call_id: provider_call_id,
      provider: provider,
      direction: direction,
      status: status,
      end_reason: end_reason,
      started_at: started_at&.to_i,
      duration_seconds: duration_seconds,
      accepted_by_agent_id: accepted_by_agent_id,
      accepted_by_agent_name: accepted_by_agent&.available_name,
      recording_url: recording_url,
      transcript: transcript
    }
  end

  # Copies the call state onto its voice_call message, whose update event refreshes the bubble and the ring
  def sync_message!(data_changes = {})
    return if message.blank?

    data = (message.content_attributes['data'] || {}).merge(
      'status' => status,
      'end_reason' => end_reason,
      'duration_seconds' => duration_seconds
    ).merge(data_changes.stringify_keys)
    message.update!(content_attributes: message.content_attributes.merge('data' => data))
  end

  private

  # An unassigned conversation goes to the agent who answers. Unanswered, it is assigned like any new one, so
  # somebody follows up. The call itself must go on when this fails.
  def assign_conversation
    return unless incoming? && status.in?(%w[in-progress no-answer failed rejected])

    conversation.call_ringing = false
    conversation.reload
    return conversation.auto_assign_after_call unless status == 'in-progress'

    # Also takes the conversation over from a bot
    Conversations::AssignmentService.new(conversation: conversation, assignee_id: accepted_by_agent_id).perform if conversation.assignee_id.blank?
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.error("[CALL] the conversation of call #{id} was not assigned: #{e.message}")
  end
end
