# The tracer tests hand this sink to the tracer transport; it holds no app
# state. A selected bundle loads it only when a tracing case is in the run.
class SpanCapture
  def initialize
    @spans = []
  end

  def spans
    @spans
  end

  def deliver(spans)
    spans.each { |span| @spans.push(span) }
  end
end
