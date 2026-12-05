# Test capture sinks shared by the fixture cases. The logger and tracer
# tests pass these to the core transports; they hold no app state.
class CapturedLog
  def initialize
    @messages = []
  end

  def messages
    @messages
  end

  def write(message)
    @messages << message
  end

  def flush
  end
end

class MessageOnlyFormatter
  def call(severity, time, progname, message)
    message.to_s
  end
end

class RecordCapture
  def initialize
    @records = []
  end

  def records
    @records
  end

  def deliver(batch)
    batch.records.each { |record| @records << record }
  end
end
