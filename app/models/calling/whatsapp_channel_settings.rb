# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): the per-inbox call settings of a WhatsApp
# Cloud channel, kept in provider_config. The inbox JSON renders them (api/v1/models/_call_routing and
# _inbox) for the Calls tab (settingsPage/calls/useCallSettingsForm.js sharedSavedValues). The missed-call
# message is saved with the inbox update (settingsPage/WhatsappCallingPage.vue buildSteps).
module Calling::WhatsappChannelSettings
  extend ActiveSupport::Concern

  RING_STRATEGIES = %w[simultaneous sequential].freeze
  RING_STEP_SECONDS_RANGE = (10..60)
  CALL_COOLDOWN_SECONDS_RANGE = (0..600)
  DEFAULT_RING_STEP_SECONDS = 20
  # The length the Calls tab allows (WhatsappCallingPage.vue MESSAGE_MAX_LENGTH)
  MISSED_CALL_MESSAGE_MAX_LENGTH = 1000

  included do
    validate :validate_missed_call_message
  end

  # Ring one agent at a time, adding the next every ring_step_seconds (Calling::WhatsappRingService)
  def sequential_ringing?
    provider_config['ring_strategy'] == 'sequential'
  end

  def ring_step_seconds
    provider_config['ring_step_seconds'] || DEFAULT_RING_STEP_SECONDS
  end

  def assignee_rings_first?
    provider_config['assignee_rings_first'] != false
  end

  def call_cooldown_seconds
    provider_config['call_cooldown_seconds'] || 0
  end

  # Whether the inbox's business hours are applied to calls, as Meta's call_hours (Calling::CallHours)
  def business_hours_calls_enabled?
    provider_config['business_hours_calls_enabled'] == true
  end

  def recording_enabled?
    provider_config['recording_enabled'] == true
  end

  # Transcription is not supported by Octopus's calling backend
  def transcription_enabled?
    false
  end

  # Whether an unanswered inbound call is followed by a WhatsApp message to the caller
  def missed_call_message_enabled?
    provider_config['missed_call_message_enabled'] == true
  end

  # An empty message sends the text the Calls tab shows as its placeholder
  def missed_call_message_text
    provider_config['missed_call_message'].presence || I18n.t('inbox.missed_call_message.default')
  end

  private

  def validate_missed_call_message
    config = provider_config || {}
    enabled = config['missed_call_message_enabled']
    message = config['missed_call_message']
    valid_enabled = enabled.nil? || [true, false].include?(enabled)
    valid_message = message.nil? || (message.is_a?(String) && message.length <= MISSED_CALL_MESSAGE_MAX_LENGTH)
    return if valid_enabled && valid_message

    errors.add(:provider_config, I18n.t('inbox.missed_call_message.invalid', max: MISSED_CALL_MESSAGE_MAX_LENGTH))
  end
end
