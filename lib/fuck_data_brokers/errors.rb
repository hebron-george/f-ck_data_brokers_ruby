# frozen_string_literal: true

module FuckDataBrokers
  # Exceptions the tool shows as plain messages instead of backtraces.
  module Errors
    # Something you can fix. Shown as a plain message.
    class Oops < StandardError; end

    # The user confirmed that they want to leave the interactive session.
    class QuitRequested < StandardError; end
  end
end
