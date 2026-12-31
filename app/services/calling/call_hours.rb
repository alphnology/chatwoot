# [ALPHNOLOGY] Octopus's own calling backend (Community Edition): applies a WhatsApp Cloud inbox's business
# hours to calls as Meta's `calling.call_hours` (call-settings.md, Call hours), so WhatsApp itself keeps calls
# out of closed hours. The inbox's working hours and timezone are the source; Meta only gets a copy.
# Holidays have no inbox equivalent, so the upcoming ones already set at Meta are kept on every push.
class Calling::CallHours
  class InvalidSchedule < StandardError; end

  # Indexed by WorkingHour#day_of_week (0 is Sunday)
  DAYS = %w[SUNDAY MONDAY TUESDAY WEDNESDAY THURSDAY FRIDAY SATURDAY].freeze
  MAX_ENTRIES_PER_DAY = 2
  MAX_HOLIDAYS = 20
  TIME_FORMAT = /\A([01]\d|2[0-3])[0-5]\d\z/

  def initialize(inbox)
    @inbox = inbox
  end

  # Whether WhatsApp enforces the hours this inbox expects: its business hours, or none at all
  def matches?(meta_call_hours = whatsapp_call_hours)
    return !enabled_at_meta?(meta_call_hours) unless applied?

    enabled_at_meta?(meta_call_hours) &&
      meta_call_hours['timezone_id'] == inbox.timezone &&
      normalized(meta_call_hours['weekly_operating_hours']) == normalized(weekly_operating_hours)
  end

  def whatsapp_call_hours
    graph.calling_settings['call_hours']
  end

  # Pushes the inbox's hours, or turns Meta's off when the inbox doesn't apply them; returns what Meta now has
  def apply!
    current = whatsapp_call_hours
    call_hours = applied? ? enabled_call_hours(current) : disabled_call_hours(current)
    return current if call_hours.nil?

    graph.update_calling_settings(call_hours: call_hours)
    call_hours
  end

  private

  attr_reader :inbox

  def applied?
    inbox.channel.business_hours_calls_enabled? && inbox.working_hours_enabled
  end

  def enabled_at_meta?(meta_call_hours)
    meta_call_hours.present? && meta_call_hours['status'] == 'ENABLED'
  end

  def enabled_call_hours(current)
    call_hours = {
      'status' => 'ENABLED',
      'timezone_id' => inbox.timezone,
      'weekly_operating_hours' => weekly_operating_hours,
      'holiday_schedule' => upcoming_holidays(current)
    }
    validate!(call_hours)
    call_hours
  end

  # Meta keeps its schedule with the status off; nothing to turn off when it has none enabled
  def disabled_call_hours(current)
    return unless enabled_at_meta?(current)

    current.slice('timezone_id', 'weekly_operating_hours').merge('status' => 'DISABLED', 'holiday_schedule' => upcoming_holidays(current))
  end

  def weekly_operating_hours
    inbox.working_hours.sort_by(&:day_of_week).reject(&:closed_all_day?).map do |working_hour|
      {
        'day_of_week' => DAYS.fetch(working_hour.day_of_week),
        'open_time' => format('%<hour>02d%<minutes>02d', hour: working_hour.open_hour, minutes: working_hour.open_minutes),
        'close_time' => format('%<hour>02d%<minutes>02d', hour: working_hour.close_hour, minutes: working_hour.close_minutes)
      }
    end
  end

  # Meta rejects holidays in the past, so only valid dates from today on are sent back
  def upcoming_holidays(current)
    today = Time.current.in_time_zone(inbox.timezone).to_date
    Array(current&.dig('holiday_schedule')).select do |holiday|
      date = parse_date(holiday['date'])
      date.present? && date >= today
    end
  end

  def normalized(entries)
    Array(entries).map { |entry| [entry['day_of_week'], entry['open_time'].to_s.rjust(4, '0'), entry['close_time'].to_s.rjust(4, '0')] }.sort
  end

  # Meta's call_hours rules, checked before the request so the admin gets an explanation instead of Meta's error
  # The timezone needs no check: Inbox only accepts TZInfo identifiers, which is what Meta takes
  def validate!(call_hours)
    weekly = call_hours['weekly_operating_hours']
    raise invalid(:no_open_days) if weekly.empty?

    weekly.group_by { |entry| entry['day_of_week'] }.each_value { |entries| validate_day!(entries) }
    validate_holidays!(call_hours['holiday_schedule'])
  end

  def validate_day!(entries)
    raise invalid(:too_many_entries, max: MAX_ENTRIES_PER_DAY) if entries.size > MAX_ENTRIES_PER_DAY

    ranges = entries.map { |entry| time_range(entry['open_time'], entry['close_time']) }.sort
    ranges.each_cons(2) { |earlier, later| raise invalid(:overlapping) if later.first < earlier.last }
  end

  def validate_holidays!(holidays)
    raise invalid(:too_many_holidays, max: MAX_HOLIDAYS) if holidays.size > MAX_HOLIDAYS

    holidays.each { |holiday| time_range(holiday['start_time'], holiday['end_time']) }
  end

  # Minutes since midnight of an open/close pair in Meta's HHMM format
  def time_range(open_time, close_time)
    raise invalid(:invalid_time) unless [open_time, close_time].all? { |time| time.to_s.match?(TIME_FORMAT) }

    range = [open_time, close_time].map { |time| (time.to_s[0, 2].to_i * 60) + time.to_s[2, 2].to_i }
    raise invalid(:close_before_open) unless range.first < range.last

    range
  end

  def parse_date(value)
    Date.strptime(value.to_s, '%Y-%m-%d')
  rescue Date::Error
    nil
  end

  def invalid(key, **)
    InvalidSchedule.new(I18n.t("errors.whatsapp.calls.call_hours.#{key}", **))
  end

  def graph
    @graph ||= Calling::WhatsappGraph.new(inbox.channel)
  end
end
