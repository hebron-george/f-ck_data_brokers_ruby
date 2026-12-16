# frozen_string_literal: true

module FuckDataBrokers
  # Time, in whole seconds and calendar days (UTC).
  module Clock
    DAY = 86_400

    def self.now
      Time.now.to_i
    end

    def self.day(stamp)
      Time.at(stamp).utc.strftime('%Y-%m-%d')
    end
  end
end
