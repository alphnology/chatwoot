require 'rails_helper'

RSpec.describe Calling::Call do
  describe 'associations' do
    it { is_expected.to belong_to(:account) }
    it { is_expected.to belong_to(:inbox) }
    it { is_expected.to belong_to(:conversation) }
    it { is_expected.to belong_to(:contact) }
    it { is_expected.to belong_to(:message).optional }
    it { is_expected.to belong_to(:accepted_by_agent).class_name('User').optional }
  end

  describe 'enums' do
    it 'stores providers as the integers of the calls table (twilio is the column default)' do
      expect(described_class.providers).to eq('twilio' => 0, 'whatsapp' => 1, 'telegram' => 2)
      expect(described_class.new.provider).to eq('twilio')
    end

    it 'stores directions as integers' do
      expect(described_class.directions).to eq('incoming' => 0, 'outgoing' => 1)
    end
  end

  describe 'validations' do
    it 'accepts every status the dashboard displays' do
      call = build(:calling_call)

      described_class::STATUSES.each do |status|
        call.status = status
        expect(call).to be_valid
      end
    end

    it 'rejects an unknown status' do
      call = build(:calling_call, status: 'answered')

      expect(call).not_to be_valid
      expect(call.errors[:status]).to be_present
    end

    it 'requires a direction' do
      expect(build(:calling_call, direction: nil)).not_to be_valid
    end

    it 'keeps provider call ids unique per provider' do
      existing = create(:calling_call, provider: :whatsapp)

      expect(build(:calling_call, provider: :whatsapp, provider_call_id: existing.provider_call_id)).not_to be_valid
      expect(build(:calling_call, provider: :twilio, provider_call_id: existing.provider_call_id)).to be_valid
    end
  end

  describe 'scopes' do
    let!(:ringing_call) { create(:calling_call, status: 'ringing', created_at: 2.minutes.ago) }
    let!(:in_progress_call) { create(:calling_call, status: 'in-progress', created_at: 1.minute.ago) }
    let!(:completed_call) { create(:calling_call, status: 'completed', created_at: 3.minutes.ago) }

    it 'filters ringing and active calls' do
      expect(described_class.ringing).to contain_exactly(ringing_call)
      expect(described_class.active).to contain_exactly(ringing_call, in_progress_call)
    end

    it 'orders newest first' do
      expect(described_class.latest_first.to_a).to eq([in_progress_call, ringing_call, completed_call])
    end
  end

  describe '#active?' do
    it 'is true only while ringing or in progress' do
      expect(build(:calling_call, status: 'ringing')).to be_active
      expect(build(:calling_call, status: 'in-progress')).to be_active
      expect(build(:calling_call, status: 'no-answer')).not_to be_active
    end
  end

  it 'attaches a recording' do
    call = create(:calling_call)
    call.recording.attach(io: StringIO.new('audio'), filename: 'call.webm', content_type: 'audio/webm')

    expect(call.reload.recording).to be_attached
  end
end
